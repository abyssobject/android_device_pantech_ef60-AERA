/*
 * SPDX-License-Identifier: Apache-2.0
 *
 * Audio bridge of the ef60 for AERA (aeraui/features/audio/bridge.hpp): PCM of one plugin
 * at a time from the abstract socket to the speaker, or to the headphones when a plug is in.
 * The mixer paths are those of the audio HAL of the ROM (audio/audio_hw.c).
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/un.h>
#include <time.h>
#include <tinyalsa/asoundlib.h>
#include <unistd.h>

static const uid_t kBrowserUid = 99090;
static const uid_t kMediaUid = 99092;
static const uid_t kDoomUid = 99094;
static const uint32_t kMagic = 0x41525041U;
static const char kSocketName[] = "aera-browser-audio-v1";
static volatile sig_atomic_t g_stop = 0;

enum { RATE = 48000, CHANNELS = 2, BITS = 16, PERIOD = 1440, PERIODS = 4 };

struct control {
  const char* name;
  const char* text; /* enum value, or NULL for a number */
  int number;
};

static const struct control kSpeakerOn[] = {
    {"SLIMBUS_0_RX Audio Mixer MultiMedia1", NULL, 1},
    {"SLIM RX1 MUX", "AIF1_PB", 0},
    {"RX7 MIX1 INP1", "RX1", 0},
    {"RX7 Digital Volume", NULL, 84},
    {"SPK DRV Volume", NULL, 8},
    {NULL, NULL, 0}};
static const struct control kSpeakerOff[] = {
    {"RX7 MIX1 INP1", "ZERO", 0},
    {"SLIM RX1 MUX", "ZERO", 0},
    {"SLIMBUS_0_RX Audio Mixer MultiMedia1", NULL, 0},
    {NULL, NULL, 0}};
static const struct control kHeadphonesOn[] = {
    {"SLIMBUS_0_RX Audio Mixer MultiMedia1", NULL, 1},
    {"SLIM RX1 MUX", "AIF1_PB", 0},
    {"SLIM RX2 MUX", "AIF1_PB", 0},
    {"RX1 MIX1 INP1", "RX1", 0},
    {"RX2 MIX1 INP1", "RX2", 0},
    {"CLASS_H_DSM MUX", "DSM_HPHL_RX1", 0},
    {"HPHL DAC Switch", NULL, 1},
    {"RX1 Digital Volume", NULL, 78},
    {"RX2 Digital Volume", NULL, 78},
    {"COMP1 Switch", NULL, 1},
    {"HPHL Volume", NULL, 20},
    {"HPHR Volume", NULL, 20},
    {NULL, NULL, 0}};
static const struct control kHeadphonesOff[] = {
    {"RX1 MIX1 INP1", "ZERO", 0},
    {"RX2 MIX1 INP1", "ZERO", 0},
    {"HPHL DAC Switch", NULL, 0},
    {"COMP1 Switch", NULL, 0},
    {"SLIM RX1 MUX", "ZERO", 0},
    {"SLIM RX2 MUX", "ZERO", 0},
    {"SLIMBUS_0_RX Audio Mixer MultiMedia1", NULL, 0},
    {"RX1 Digital Volume", NULL, 84},
    {NULL, NULL, 0}};

static void Apply(struct mixer* mixer, const struct control* control) {
  for (; control->name; ++control) {
    struct mixer_ctl* ctl = mixer_get_ctl_by_name(mixer, control->name);
    int failed = !ctl;
    if (ctl && control->text) {
      failed = mixer_ctl_set_enum_by_string(ctl, control->text) != 0;
    } else if (ctl) {
      for (unsigned int i = 0; i < mixer_ctl_get_num_values(ctl); ++i)
        failed |= mixer_ctl_set_value(ctl, i, control->number) != 0;
    }
    if (failed) fprintf(stderr, "AERA audio: cannot set '%s'\n", control->name);
  }
}

/* The jack is the input device of the sound card that has the headphone switch. */
static int HeadphonesPlugged(void) {
  for (int i = 0; i < 32; ++i) {
    char path[32];
    snprintf(path, sizeof(path), "/dev/input/event%d", i);
    const int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) continue;
    unsigned long supported[2] = {0}, state[2] = {0};
    const int jack = ioctl(fd, EVIOCGBIT(EV_SW, sizeof(supported)), supported) >= 0 &&
                     (supported[0] & (1UL << SW_HEADPHONE_INSERT));
    const int plugged = jack && ioctl(fd, EVIOCGSW(sizeof(state)), state) >= 0 &&
                        (state[0] & (1UL << SW_HEADPHONE_INSERT));
    close(fd);
    if (jack) return plugged;
  }
  return 0;
}

static void Stop(int signal_number) {
  (void)signal_number;
  g_stop = 1;
}

static int ReadAll(int fd, void* output, size_t size) {
  uint8_t* cursor = output;
  while (size && !g_stop) {
    const ssize_t count = read(fd, cursor, size);
    if (count > 0) {
      cursor += count;
      size -= (size_t)count;
      continue;
    }
    if (count < 0 && errno == EINTR) continue;
    return 0;
  }
  return size == 0;
}

static void PlayClient(int client) {
  struct ucred credentials = {0};
  socklen_t credentials_size = sizeof(credentials);
  if (getsockopt(client, SOL_SOCKET, SO_PEERCRED, &credentials, &credentials_size) != 0 ||
      credentials_size != sizeof(credentials) ||
      (credentials.uid != kBrowserUid && credentials.uid != kMediaUid &&
       credentials.uid != kDoomUid)) {
    return;
  }
  uint32_t hello[4] = {0};
  if (!ReadAll(client, hello, sizeof(hello)) || hello[0] != kMagic || hello[1] != RATE ||
      hello[2] != CHANNELS || hello[3] != BITS) {
    return;
  }

  struct mixer* mixer = mixer_open(0);
  if (!mixer) {
    fprintf(stderr, "AERA audio: no sound card\n");
    return;
  }
  int headphones = HeadphonesPlugged();
  Apply(mixer, headphones ? kHeadphonesOn : kSpeakerOn);

  struct pcm_config config = {0};
  config.channels = CHANNELS;
  config.rate = RATE;
  config.format = PCM_FORMAT_S16_LE;
  config.period_size = PERIOD;
  config.period_count = PERIODS;
  struct pcm* pcm = pcm_open(0, 0, PCM_OUT, &config);
  if (!pcm || !pcm_is_ready(pcm)) {
    fprintf(stderr, "AERA audio: cannot open the PCM: %s\n",
            pcm ? pcm_get_error(pcm) : "no memory");
  } else {
    /* 10 ms at a time; the blocking write is the clock of the client. */
    int16_t buffer[RATE / 100 * CHANNELS];
    unsigned int blocks = 0;
    size_t filled = 0;
    while (!g_stop) {
      const ssize_t count = read(client, (uint8_t*)buffer + filled, sizeof(buffer) - filled);
      if (count < 0 && errno == EINTR) continue;
      if (count <= 0) break;
      filled += (size_t)count;
      const size_t frames = filled / (CHANNELS * sizeof(int16_t));
      const size_t used = frames * CHANNELS * sizeof(int16_t);
      if (!frames) continue;
      /* An underrun (pause, seek) is recovered by the next write. */
      if (pcm_write(pcm, buffer, used) != 0 && pcm_write(pcm, buffer, used) != 0) {
        fprintf(stderr, "AERA audio: write failed: %s\n", pcm_get_error(pcm));
        break;
      }
      filled -= used;
      memmove(buffer, (uint8_t*)buffer + used, filled);
      if (++blocks % 50 == 0 && HeadphonesPlugged() != headphones) {
        Apply(mixer, headphones ? kHeadphonesOff : kSpeakerOff);
        headphones = !headphones;
        Apply(mixer, headphones ? kHeadphonesOn : kSpeakerOn);
      }
    }
  }
  if (pcm) pcm_close(pcm);
  Apply(mixer, headphones ? kHeadphonesOff : kSpeakerOff);
  mixer_close(mixer);
}

int main(int argc, char** argv) {
  if (argc != 2 || strcmp(argv[1], "--browser-audio") != 0 || getuid() != 0) {
    fprintf(stderr, "Usage (root recovery only): aera-audio-bridge --browser-audio\n");
    return 64;
  }

  /* No SA_RESTART: a signal has to end a blocked accept or read, so the path is closed. */
  struct sigaction action = {0};
  action.sa_handler = Stop;
  sigaction(SIGTERM, &action, NULL);
  sigaction(SIGINT, &action, NULL);
  signal(SIGPIPE, SIG_IGN);
  prctl(PR_SET_PDEATHSIG, SIGTERM, 0, 0, 0);

  const int server = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (server < 0) return 70;
  struct sockaddr_un address = {0};
  address.sun_family = AF_UNIX;
  memcpy(address.sun_path + 1, kSocketName, sizeof(kSocketName) - 1);
  const socklen_t address_size = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + 1 +
                                             sizeof(kSocketName) - 1);
  if (bind(server, (const struct sockaddr*)&address, address_size) != 0 ||
      listen(server, 1) != 0) {
    close(server);
    return 70;
  }

  while (!g_stop) {
    const int client = accept4(server, NULL, NULL, SOCK_CLOEXEC);
    if (client < 0) {
      if (errno == EINTR) continue;
      break;
    }
    PlayClient(client);
    close(client);
  }
  close(server);
  return 0;
}
