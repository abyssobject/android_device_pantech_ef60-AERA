/*
 * aera-cellular-provider of the ef60: mobile data of AERA Recovery on the MSM8974 modem with the
 * mainline drivers (q6v5-mss, BAM-DMUX, rmtfs, QMI over QMUX).
 *
 * Interface (bootable/recovery/aera_mobile/client.hpp): requests on the SOCK_SEQPACKET socket
 * /dev/socket/aera-cellular ("connect {json}", "disconnect", "disconnect-async",
 * "verify-pin {json}"), state in /tmp/aera-cellular/status.json.
 *
 * The modem runs only between "connect" and "disconnect". Its EFS partitions are opened read
 * only (rmtfs -r); the firmware is read from the modem partition. While it runs a shared lock on
 * the operation lease is held, so that nothing replaces those partitions underneath it.
 *
 * SPDX-License-Identifier: Apache-2.0
 */
#include <android-base/logging.h>
#include <android-base/properties.h>
#include <android-base/stringprintf.h>
#include <json/json.h>
#include <openssl/sha.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstring>
#include <fstream>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <arpa/inet.h>
#include <dirent.h>
#include <fcntl.h>
#include <net/if.h>
#include <net/route.h>
#include <poll.h>
#include <signal.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#include "Qmux.h"

namespace qmi = android::hardware::radio::ef60::qmi;
using android::base::StringPrintf;
using namespace std::chrono_literals;

namespace {

constexpr char kSocket[] = "/dev/socket/aera-cellular";
constexpr char kDir[] = "/tmp/aera-cellular";
constexpr char kStatus[] = "/tmp/aera-cellular/status.json";
constexpr char kModemMount[] = "/tmp/aera-cellular/modem";
constexpr char kLease[] = "/tmp/aera-cellular-operation.lock";
constexpr char kFirmware[] = "/vendor/firmware";
constexpr char kModemPartition[] = "/dev/block/by-name/modem";
constexpr char kRmtfs[] = "/system/bin/ef60-rmtfs";
constexpr char kQmiPort[] = "/dev/wwan0qmi0";
constexpr char kInterface[] = "wwan0";
constexpr char kResolver[] = "/system/etc/resolv.conf";

// QMI services and messages
constexpr uint8_t kWda = 0x1a;
constexpr uint16_t kDmsSetOperatingMode = 0x002e;
constexpr uint16_t kUimReadTransparent = 0x0020;
constexpr uint16_t kUimVerifyPin = 0x0026;
constexpr uint16_t kUimGetCardStatus = 0x002f;
constexpr uint16_t kNasGetSignalStrength = 0x0020;
constexpr uint16_t kNasGetServingSystem = 0x0024;
constexpr uint16_t kWdaSetDataFormat = 0x0020;
constexpr uint16_t kWdsStartNetwork = 0x0020;
constexpr uint16_t kWdsStopNetwork = 0x0021;
constexpr uint16_t kWdsGetPacketServiceStatus = 0x0022;
constexpr uint16_t kWdsGetRuntimeSettings = 0x002d;
constexpr uint16_t kWdsBindDataPort = 0x0089;
constexpr uint16_t kSioPortA2MuxRmnet0 = 0x0e04;

struct Status {
    bool enabled = false;
    bool connected = false;
    bool registered = false;
    bool signalValid = false;
    int signalDbm = 0;
    int bars = -1;
    int subscription = 0;
    std::string state = "off";
    std::string message = "Mobile data is off";
    std::string technology;
    std::string operatorName;
    std::string address;
    std::string interface;
    int simSlot = 0;
    std::string simId;
    std::string simState;
    int pinRetries = -1;
    int pinAttempt = 0;
    std::string pinRequest;
    std::string pinOutcome, pinResultId, pinResultRequest;
};

std::mutex gLock;  // status, PIN and request
Status gStatus;
std::string gPin;  // handed over by verify-pin, wiped after use
std::atomic<bool> gCancel = false;
std::atomic<bool> gRunning = false;  // a session thread is at work
std::thread gSession;

bool hardwarePresent() {
    return access(kModemPartition, R_OK) == 0 && access("/dev/qcom_rmtfs_mem1", F_OK) == 0;
}

/** Writes the status file atomically. Caller holds gLock. */
void publishLocked() {
    Json::Value v;
    v["version"] = 1;
    v["pid"] = getpid();
    std::string boot;
    std::ifstream("/proc/sys/kernel/random/boot_id") >> boot;
    v["boot_id"] = boot;
    v["available"] = hardwarePresent();
    v["enabled"] = gStatus.enabled;
    v["connected"] = gStatus.connected;
    v["registered"] = gStatus.registered;
    v["signal_valid"] = gStatus.signalValid;
    v["signal_dbm"] = gStatus.signalDbm;
    v["bars"] = gStatus.bars;
    v["subscription"] = gStatus.subscription;
    v["state"] = gStatus.state;
    v["message"] = gStatus.message;
    v["technology"] = gStatus.technology;
    v["operator"] = gStatus.operatorName;
    v["address"] = gStatus.address;
    v["interface"] = gStatus.interface;
    v["sim_slot"] = gStatus.simSlot;
    v["sim_id"] = gStatus.simId;
    v["sim_state"] = gStatus.simState;
    v["pin_retries"] = gStatus.pinRetries;
    v["pin_attempt"] = gStatus.pinAttempt;
    v["pin_request"] = gStatus.pinRequest;
    v["pin_result"]["outcome"] = gStatus.pinOutcome;
    v["pin_result"]["id"] = gStatus.pinResultId;
    v["pin_result"]["request"] = gStatus.pinResultRequest;
    Json::Value sim;
    if (gStatus.simSlot > 0) {
        sim["slot"] = gStatus.simSlot;
        sim["retries"] = gStatus.pinRetries;
        sim["id"] = gStatus.simId;
        sim["state"] = gStatus.simState;
        v["sims"].append(sim);
    }
    Json::StreamWriterBuilder writer;
    writer["indentation"] = "";
    const std::string text = Json::writeString(writer, v);
    const std::string tmp = std::string(kStatus) + ".new";
    const int fd = open(tmp.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) {
        PLOG(ERROR) << "Cannot write " << tmp;
        return;
    }
    const bool ok = write(fd, text.data(), text.size()) == static_cast<ssize_t>(text.size());
    close(fd);
    if (ok) rename(tmp.c_str(), kStatus);
}

template <typename F>
void update(F&& change) {
    const std::lock_guard lock(gLock);
    change(gStatus);
    publishLocked();
}

void setState(const char* state, const std::string& message) {
    LOG(INFO) << state << ": " << message;
    update([&](Status& s) {
        s.state = state;
        s.message = message;
    });
}

/** Sleeps in steps; false when the session was cancelled. */
bool wait(std::chrono::milliseconds duration) {
    const auto end = std::chrono::steady_clock::now() + duration;
    while (!gCancel && std::chrono::steady_clock::now() < end) std::this_thread::sleep_for(100ms);
    return !gCancel;
}

// ---- Modem firmware and remote processor ---------------------------------------------------

bool isModemFirmware(const char* name) {
    return strncmp(name, "mba.", 4) == 0 || strncmp(name, "modem.", 6) == 0;
}

void removeFirmware() {
    std::unique_ptr<DIR, int (*)(DIR*)> dir(opendir(kFirmware), closedir);
    if (!dir) return;
    while (const dirent* entry = readdir(dir.get())) {
        if (isModemFirmware(entry->d_name)) unlinkat(dirfd(dir.get()), entry->d_name, 0);
    }
}

bool copyFile(const std::string& from, const std::string& to) {
    std::ifstream in(from, std::ios::binary);
    std::ofstream out(to, std::ios::binary | std::ios::trunc);
    if (!in || !out) return false;
    out << in.rdbuf();
    out.close();
    return !in.bad() && out.good();
}

/**
 * The kernel reads the firmware from /vendor/firmware when the remote processor starts. It has to
 * be a copy: the policy does not let the kernel follow a link into /tmp, and the partition is not
 * to stay mounted while AERA may back it up or restore it.
 */
bool copyFirmware() {
    mkdir(kModemMount, 0700);
    mkdir("/vendor", 0755);
    mkdir(kFirmware, 0755);
    if (mount(kModemPartition, kModemMount, "vfat", MS_RDONLY | MS_NOSUID | MS_NODEV, nullptr)) {
        PLOG(ERROR) << "Cannot mount " << kModemPartition;
        return false;
    }
    bool ok = false;
    const std::string image = std::string(kModemMount) + "/image";
    if (std::unique_ptr<DIR, int (*)(DIR*)> dir(opendir(image.c_str()), closedir); dir) {
        ok = true;
        bool mba = false;
        while (const dirent* entry = readdir(dir.get())) {
            if (!isModemFirmware(entry->d_name)) continue;
            mba = mba || strcmp(entry->d_name, "mba.b00") == 0;
            ok = ok && copyFile(image + "/" + entry->d_name,
                                std::string(kFirmware) + "/" + entry->d_name);
        }
        ok = ok && mba;
    }
    if (umount(kModemMount)) PLOG(ERROR) << "umount " << kModemMount;
    rmdir(kModemMount);
    return ok;
}

std::string modemRproc() {
    for (int i = 0; i < 8; i++) {
        const std::string base = StringPrintf("/sys/class/remoteproc/remoteproc%d", i);
        std::string firmware;
        std::ifstream(base + "/firmware") >> firmware;
        if (firmware == "mba.b00" || firmware == "mba.mbn") return base;
    }
    return "";
}

pid_t startRmtfs() {
    const pid_t child = fork();
    if (child != 0) return child;
    // the modem stops with its file server if this process dies
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    execl(kRmtfs, kRmtfs, "-r", "-P", "-o", "/dev/block/by-name", "-s", nullptr);
    _exit(127);
}

/** SIGTERM makes rmtfs stop the remote processor before it exits. */
void stopRmtfs(pid_t pid) {
    if (pid > 0) {
        kill(pid, SIGTERM);
        bool gone = false;
        for (int i = 0; i < 200 && !gone; i++) {
            gone = waitpid(pid, nullptr, WNOHANG) != 0;
            if (!gone) std::this_thread::sleep_for(100ms);
        }
        if (!gone) {
            LOG(ERROR) << "rmtfs did not exit";
            kill(pid, SIGKILL);
            waitpid(pid, nullptr, 0);
        }
    }
    const std::string rproc = modemRproc();
    std::string state;
    if (!rproc.empty()) std::ifstream(rproc + "/state") >> state;
    if (!state.empty() && state != "offline") {
        std::ofstream(rproc + "/state") << "stop";
    }
}

// ---- Network interface ---------------------------------------------------------------------

struct Socket {
    int fd = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    ~Socket() {
        if (fd >= 0) close(fd);
    }
};

bool setAddress(int fd, unsigned long request, const std::string& address) {
    ifreq req{};
    strlcpy(req.ifr_name, kInterface, IFNAMSIZ);
    auto* sin = reinterpret_cast<sockaddr_in*>(&req.ifr_addr);
    sin->sin_family = AF_INET;
    if (inet_pton(AF_INET, address.c_str(), &sin->sin_addr) != 1) return false;
    return ioctl(fd, request, &req) == 0;
}

bool setLink(bool up) {
    Socket sock;
    ifreq req{};
    strlcpy(req.ifr_name, kInterface, IFNAMSIZ);
    if (ioctl(sock.fd, SIOCGIFFLAGS, &req)) return false;
    if (up) {
        req.ifr_flags |= IFF_UP;
    } else {
        req.ifr_flags &= ~IFF_UP;
    }
    return ioctl(sock.fd, SIOCSIFFLAGS, &req) == 0;
}

bool configureInterface(const std::string& address, int prefix, int mtu) {
    Socket sock;
    const uint32_t mask = htonl(prefix == 0 ? 0 : ~0u << (32 - prefix));
    char text[INET_ADDRSTRLEN] = {};
    inet_ntop(AF_INET, &mask, text, sizeof(text));
    if (!setAddress(sock.fd, SIOCSIFADDR, address) || !setAddress(sock.fd, SIOCSIFNETMASK, text)) {
        PLOG(ERROR) << "Cannot set the address of " << kInterface;
        return false;
    }
    if (mtu >= 576) {
        ifreq req{};
        strlcpy(req.ifr_name, kInterface, IFNAMSIZ);
        req.ifr_mtu = mtu;
        if (ioctl(sock.fd, SIOCSIFMTU, &req)) PLOG(WARNING) << "MTU " << mtu;
    }
    if (!setLink(true)) {
        PLOG(ERROR) << "Cannot bring up " << kInterface;
        return false;
    }
    // Raw IP link: the default route needs no gateway. The higher metric keeps Wi-Fi preferred.
    rtentry route{};
    for (auto* a : {&route.rt_dst, &route.rt_genmask}) a->sa_family = AF_INET;
    route.rt_flags = RTF_UP;
    route.rt_metric = 601;
    char device[IFNAMSIZ];
    strlcpy(device, kInterface, IFNAMSIZ);
    route.rt_dev = device;
    if (ioctl(sock.fd, SIOCADDRT, &route) && errno != EEXIST) {
        PLOG(ERROR) << "Cannot add the default route";
        return false;
    }
    return true;
}

void clearInterface() {
    Socket sock;
    setAddress(sock.fd, SIOCSIFADDR, "0.0.0.0");
    setLink(false);
}

bool wifiHasAddress() {
    Socket sock;
    ifreq req{};
    strlcpy(req.ifr_name, "wlan0", IFNAMSIZ);
    return ioctl(sock.fd, SIOCGIFADDR, &req) == 0;
}

std::string gResolverBefore, gResolverWritten;

/** The resolver of the recovery is a plain file; Wi-Fi keeps its own while it is connected. */
void setResolver(const std::vector<std::string>& servers) {
    if (wifiHasAddress() || servers.empty()) return;
    std::ifstream in(kResolver);
    gResolverBefore.assign(std::istreambuf_iterator<char>(in), {});
    gResolverWritten.clear();
    for (const auto& server : servers) gResolverWritten += "nameserver " + server + "\n";
    std::ofstream(kResolver, std::ios::trunc) << gResolverWritten;
    android::base::SetProperty("net.dns1", servers[0]);
    android::base::SetProperty("net.dns2", servers.size() > 1 ? servers[1] : "");
}

void restoreResolver() {
    if (gResolverWritten.empty()) return;
    std::ifstream in(kResolver);
    const std::string now(std::istreambuf_iterator<char>(in), {});
    if (now == gResolverWritten) std::ofstream(kResolver, std::ios::trunc) << gResolverBefore;
    gResolverWritten.clear();
}

// ---- QMI -----------------------------------------------------------------------------------

struct Card {
    bool present = false;
    uint8_t pin1State = 0;
    int pinRetries = -1;
};

Card cardStatus(qmi::Qmux& qmux) {
    Card card;
    const auto resp = qmux.request(qmi::UIM, kUimGetCardStatus);
    const auto v = resp ? resp->find(0x10) : std::nullopt;
    // index(2) x4, num_slot(1); per slot card_state upin_state upin_retries upuk_retries
    // error_code num_app; per application type state perso_state perso_feature perso_retries
    // perso_unblock_retries aid_len aid[] univ_pin pin1_state pin1_retries puk1_retries ...
    if (!v || v->size() < 15 || (*v)[8] < 1) return card;
    const auto& b = *v;
    card.present = b[9] == 1;
    size_t o = 15;
    if (b[14] > 0 && o + 7 <= b.size()) {
        const size_t aid = b[o + 6];
        if (o + 7 + aid + 4 <= b.size()) {
            card.pin1State = b[o + 7 + aid + 1];
            card.pinRetries = b[o + 7 + aid + 2];
        }
    }
    return card;
}

/** A stable identifier of the SIM that does not reveal its number: SHA-256 of the ICCID. */
std::string simId(qmi::Qmux& qmux) {
    qmi::Tlvs req;
    const uint8_t session[] = {6 /* card in slot 1 */, 0};
    const uint8_t file[] = {0xe2, 0x2f, 2, 0x00, 0x3f};  // EF_ICCID under the MF
    const uint8_t whole[] = {0, 0, 0, 0};
    req.add(0x01, session, sizeof(session)).add(0x02, file, sizeof(file));
    req.add(0x03, whole, sizeof(whole));
    const auto resp = qmux.request(qmi::UIM, kUimReadTransparent, req);
    const auto data = resp ? resp->find(0x11) : std::nullopt;
    if (!data || data->size() < 3) return "";
    uint8_t digest[SHA256_DIGEST_LENGTH];
    SHA256(data->data() + 2, data->size() - 2, digest);
    std::string id;
    for (const uint8_t c : digest) id += StringPrintf("%02x", c);
    return id;
}

/** Waits until the SIM is usable, asking for its PIN through the status file if it has one. */
bool unlockSim(qmi::Qmux& qmux, Card card) {
    const std::string id = simId(qmux);
    int request = 0;
    while (!gCancel) {
        if (card.pin1State == 2 || card.pin1State == 3 || card.pin1State == 0) {
            update([&](Status& s) {
                s.simState = "ready";
                s.pinRequest.clear();
            });
            return true;
        }
        if (card.pin1State != 1) {
            update([&](Status& s) {
                s.simState = card.pin1State == 4 ? "puk_required" : "blocked";
            });
            setState("error", card.pin1State == 4 ? "PUK required" : "SIM is blocked");
            return false;
        }
        const std::string token = StringPrintf("%d-%d", getpid(), ++request);
        {
            const std::lock_guard lock(gLock);
            gPin.clear();
        }
        update([&](Status& s) {
            s.state = "pin_required";
            s.message = "SIM PIN required";
            s.simState = "pin_required";
            s.simId = id;
            s.pinRetries = card.pinRetries;
            s.pinRequest = token;
        });
        std::string pin;
        while (pin.empty()) {
            if (!wait(200ms)) return false;
            const std::lock_guard lock(gLock);
            pin.swap(gPin);
        }
        setState("verifying_pin", "Verifying SIM PIN");
        qmi::Bytes info = {1 /* PIN1 */, static_cast<uint8_t>(pin.size())};
        info.insert(info.end(), pin.begin(), pin.end());
        qmi::Tlvs req;
        const uint8_t session[] = {0 /* primary GW provisioning */, 0};
        req.add(0x01, session, sizeof(session)).add(0x02, info.data(), info.size());
        const bool ok = qmux.request(qmi::UIM, kUimVerifyPin, req).has_value();
        std::fill(pin.begin(), pin.end(), 0);
        std::fill(info.begin(), info.end(), 0);
        update([&](Status& s) {
            s.pinAttempt++;
            s.pinOutcome = ok ? "success" : "failed";
            s.pinResultId = id;
            s.pinResultRequest = token;
        });
        if (!wait(1s)) return false;
        card = cardStatus(qmux);
    }
    return false;
}

void readRadio(qmi::Qmux& qmux) {
    bool registered = false, valid = false;
    int dbm = 0, bars = -1;
    std::string name, technology;
    if (const auto resp = qmux.request(qmi::NAS, kNasGetServingSystem)) {
        // registration_state cs_attach ps_attach selected_network n radio_if[n]
        if (const auto sys = resp->find(0x01); sys && sys->size() >= 5) {
            registered = (*sys)[0] == 1 && (*sys)[2] == 1;
            uint8_t radio = 0;
            for (size_t i = 0; i < (*sys)[4] && 5 + i < sys->size(); i++) radio = (*sys)[5 + i];
            technology = radio == 8 ? "4G" : radio == 5 ? "3G" : radio == 4 ? "2G" : "";
        }
        if (const auto plmn = resp->find(0x12); plmn && plmn->size() >= 5) {
            const size_t n = std::min<size_t>((*plmn)[4], plmn->size() - 5);
            name.assign(plmn->begin() + 5, plmn->begin() + 5 + n);
        }
    }
    if (const auto resp = qmux.request(qmi::NAS, kNasGetSignalStrength)) {
        if (const auto v = resp->find(0x01); v && v->size() >= 2 && (*v)[1] != 0) {
            dbm = static_cast<int8_t>((*v)[0]);
            valid = dbm < 0 && dbm > -125;
            bars = !valid ? -1 : dbm >= -70 ? 4 : dbm >= -85 ? 3 : dbm >= -100 ? 2
                                                       : dbm >= -110 ? 1 : 0;
        }
    }
    update([&](Status& s) {
        s.registered = registered;
        s.signalValid = valid;
        s.signalDbm = valid ? dbm : 0;
        s.bars = bars;
        s.operatorName = name;
        s.technology = technology;
    });
}

std::string ipv4(const qmi::Bytes& v) {
    if (v.size() < 4) return "";
    return StringPrintf("%u.%u.%u.%u", v[3], v[2], v[1], v[0]);
}

struct DataCall {
    int client = -1;
    uint32_t handle = 0;
};

bool startData(qmi::Qmux& qmux, const std::string& apn, DataCall* call) {
    // link layer protocol 2 = raw IP, what the BAM-DMUX devices carry
    qmux.request(kWda, kWdaSetDataFormat, qmi::Tlvs().u32(0x11, 2));
    call->client = qmux.newClient(qmi::WDS);
    if (call->client < 0) return false;
    const uint8_t port[] = {kSioPortA2MuxRmnet0 & 0xff, kSioPortA2MuxRmnet0 >> 8};
    if (!qmux.requestAs(qmi::WDS, call->client, kWdsBindDataPort,
                        qmi::Tlvs().add(0x01, port, sizeof(port)))) {
        return false;
    }
    qmi::Tlvs start;
    if (!apn.empty()) start.add(0x14, apn.data(), apn.size());
    start.u8(0x19, 4);
    uint16_t error = 0;
    const auto started = qmux.requestAs(qmi::WDS, call->client, kWdsStartNetwork, start, &error,
                                        60000);
    const auto handle = started ? started->find(0x01) : std::nullopt;
    if (!handle || handle->size() < 4) {
        LOG(ERROR) << "WDS start network failed: QMI error " << error;
        return false;
    }
    call->handle = (*handle)[0] | (*handle)[1] << 8 | (*handle)[2] << 16 | (*handle)[3] << 24;

    const auto settings = qmux.requestAs(qmi::WDS, call->client, kWdsGetRuntimeSettings,
                                         qmi::Tlvs().u32(0x10, 0x3f10));
    const auto address = settings ? settings->find(0x1e) : std::nullopt;
    if (!address) return false;
    int prefix = 0;
    if (const auto mask = settings->find(0x21); mask && mask->size() >= 4) {
        for (const uint8_t b : *mask) prefix += __builtin_popcount(b);
    }
    if (prefix <= 0 || prefix > 30) prefix = 30;
    int mtu = 0;
    if (const auto v = settings->find(0x29); v && v->size() >= 4) mtu = (*v)[0] | (*v)[1] << 8;
    std::vector<std::string> dns;
    for (const uint8_t type : {0x15, 0x16}) {
        if (const auto v = settings->find(type); v && ipv4(*v) != "0.0.0.0") {
            dns.push_back(ipv4(*v));
        }
    }
    const std::string ip = ipv4(*address);
    if (!configureInterface(ip, prefix, mtu)) return false;
    setResolver(dns);
    update([&](Status& s) {
        s.connected = true;
        s.address = ip;
        s.interface = kInterface;
    });
    return true;
}

// ---- One connection, from starting the modem to stopping it ----------------------------------

void connection(qmi::Qmux& qmux, const std::string& apn) {
    // 0 = online
    if (!qmux.request(qmi::DMS, kDmsSetOperatingMode, qmi::Tlvs().u8(0x01, 0), nullptr, 20000)) {
        LOG(WARNING) << "Cannot set the modem online";
    }
    setState("starting", "Checking the SIM card");
    Card card;
    for (int i = 0; i < 16 && !card.present; i++) {
        card = cardStatus(qmux);
        if (!card.present && !wait(500ms)) return;
    }
    if (!card.present) {
        setState("no_sim", "No SIM card detected");
        return;
    }
    update([](Status& s) { s.simSlot = 1; });
    if (!unlockSim(qmux, card)) return;

    setState("searching", "Searching for a network");
    bool registered = false;
    for (int i = 0; i < 90 && !registered; i++) {
        readRadio(qmux);
        {
            const std::lock_guard lock(gLock);
            registered = gStatus.registered;
        }
        if (!registered && !wait(1s)) return;
    }
    if (!registered) {
        setState("error", "No mobile network found");
        return;
    }
    setState("connecting", "Connecting mobile data");
    DataCall call;
    if (!startData(qmux, apn, &call)) {
        setState("error", "The network refused the data connection. Check the APN");
        return;
    }
    setState("connected", "Mobile data connected");
    while (wait(3s) && qmux.connected()) {
        readRadio(qmux);
        const auto status = qmux.requestAs(qmi::WDS, call.client, kWdsGetPacketServiceStatus);
        if (status && status->u8(0x01).value_or(2) == 1) {
            setState("error", "The network ended the data connection");
            break;
        }
    }
    if (qmux.connected()) {
        qmux.requestAs(qmi::WDS, call.client, kWdsStopNetwork, qmi::Tlvs().u32(0x01, call.handle));
    }
}

void session(std::string apn, int lease) {
    pid_t rmtfs = -1;
    auto qmux = std::make_unique<qmi::Qmux>();
    setState("starting", "Starting the modem");
    if (!copyFirmware()) {
        setState("error", "Cannot read the modem firmware");
    } else if ((rmtfs = startRmtfs()) < 0) {
        setState("error", "Cannot start the modem");
    } else {
        for (int i = 0; i < 300 && access(kQmiPort, R_OK | W_OK) != 0; i++) {
            if (!wait(100ms) || waitpid(rmtfs, nullptr, WNOHANG) != 0) break;
        }
        if (!gCancel && access(kQmiPort, R_OK | W_OK) == 0 &&
            qmux->start(kQmiPort, nullptr, nullptr)) {
            connection(*qmux, apn);
        } else if (!gCancel) {
            setState("error", "The modem did not start");
        }
    }

    // A state the user has to see ("No SIM card detected", an error) is kept; the modem goes.
    bool failed;
    {
        const std::lock_guard lock(gLock);
        failed = !gCancel && (gStatus.state == "error" || gStatus.state == "no_sim");
    }
    clearInterface();
    restoreResolver();
    if (!failed) setState("stopping", "Stopping the modem");
    stopRmtfs(rmtfs);
    // the reader ends when the port is gone; if it is still there, leave the object alone
    for (int i = 0; i < 50 && qmux->connected(); i++) std::this_thread::sleep_for(100ms);
    if (qmux->connected()) {
        LOG(ERROR) << "The QMI port is still open";
        qmux.release();
    } else {
        qmux->join();
    }
    removeFirmware();
    close(lease);
    update([&](Status& s) {
        const Status old = s;
        s = Status{};
        s.subscription = old.subscription;
        s.pinOutcome = old.pinOutcome;
        s.pinResultId = old.pinResultId;
        s.pinResultRequest = old.pinResultRequest;
        if (failed) {
            s.state = old.state;
            s.message = old.message;
        }
    });
    gRunning = false;
}

void stopSession() {
    gCancel = true;
    if (gSession.joinable()) gSession.join();
    gCancel = false;
}

std::string connect(const std::string& text) {
    Json::Value v;
    Json::CharReaderBuilder builder;
    std::unique_ptr<Json::CharReader> reader(builder.newCharReader());
    if (!reader->parse(text.data(), text.data() + text.size(), &v, nullptr) || !v.isObject()) {
        return "Invalid request";
    }
    const std::string apn = v.get("apn", "").asString();
    const int subscription = v.get("subscription", 0).asInt();
    if (subscription > 1) return "This device has one SIM slot";
    if (!hardwarePresent()) return "The modem is not available";
    if (gRunning) return "Mobile data is already on";
    if (gSession.joinable()) gSession.join();
    gCancel = false;  // a "disconnect-async" leaves it set
    const int lease =open(kLease, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (lease < 0 || flock(lease, LOCK_SH | LOCK_NB)) {
        if (lease >= 0) close(lease);
        return "A storage operation is running";
    }
    update([&](Status& s) {
        s = Status{};
        s.enabled = true;
        s.subscription = subscription;
        s.state = "starting";
        s.message = "Starting the modem";
    });
    gRunning = true;
    gSession = std::thread(session, apn, lease);
    return "OK";
}

std::string verifyPin(const std::string& text) {
    Json::Value v;
    Json::CharReaderBuilder builder;
    std::unique_ptr<Json::CharReader> reader(builder.newCharReader());
    if (!reader->parse(text.data(), text.data() + text.size(), &v, nullptr) || !v.isObject()) {
        return "Invalid request";
    }
    const std::string pin = v.get("pin", "").asString();
    const std::lock_guard lock(gLock);
    if (gStatus.state != "pin_required" || v.get("request", "").asString() != gStatus.pinRequest ||
        pin.size() < 4 || pin.size() > 8 ||
        pin.find_first_not_of("0123456789") != std::string::npos) {
        return "No PIN is expected";
    }
    gPin = pin;
    return "OK";
}

void reply(int client, const std::string& text) {
    send(client, text.data(), text.size(), MSG_NOSIGNAL);
}

}  // namespace

int main(int, char** argv) {
    android::base::InitLogging(argv, android::base::KernelLogger);
    signal(SIGPIPE, SIG_IGN);
    mkdir(kDir, 0700);
    unlink(kSocket);
    const int server = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    sockaddr_un address{};
    address.sun_family = AF_UNIX;
    strlcpy(address.sun_path, kSocket, sizeof(address.sun_path));
    umask(0077);
    if (server < 0 || bind(server, reinterpret_cast<sockaddr*>(&address), sizeof(address)) ||
        listen(server, 4)) {
        PLOG(ERROR) << "Cannot create " << kSocket;
        return 1;
    }
    umask(0022);
    update([](Status&) {});

    for (;;) {
        const int client = TEMP_FAILURE_RETRY(accept4(server, nullptr, nullptr, SOCK_CLOEXEC));
        if (client < 0) {
            PLOG(ERROR) << "accept";
            return 1;
        }
        pollfd p{client, POLLIN, 0};
        char buffer[1024];
        const ssize_t n = TEMP_FAILURE_RETRY(poll(&p, 1, 1000)) > 0
                                  ? recv(client, buffer, sizeof(buffer), 0)
                                  : -1;
        if (n > 0) {
            const std::string command(buffer, n);
            if (command.rfind("connect ", 0) == 0) {
                reply(client, connect(command.substr(8)));
            } else if (command.rfind("verify-pin ", 0) == 0) {
                reply(client, verifyPin(command.substr(11)));
            } else if (command == "disconnect-async") {
                reply(client, "OK");
                gCancel = true;
            } else if (command == "disconnect") {
                // answered when the modem is off: the caller is about to write partitions
                stopSession();
                update([](Status& s) {
                    s.state = "off";
                    s.message = "Mobile data is off";
                });
                reply(client, "OK");
            } else {
                reply(client, "Unknown request");
            }
            std::fill(std::begin(buffer), std::end(buffer), 0);
        }
        close(client);
    }
}
