// flsurf: the Force controller as a MIDI surface for link mode (the ForceLink controller script on the Live III), over TCP.
// Based on forcelink: owns the controller (Force MPC stopped), replays the start-up handshake, keeps the heartbeat.
// One TCP client (port 6770), raw MIDI both ways:
//   controller -> client: as sent, except heartbeat/identity replies (dropped); pads renumbered when "notemap on".
//   client -> controller: sysex to the Public port, other messages to Private, paced; F0 7D 46 <text> F7 runs a
//     flcmd text command (e.g. "qlink 1 Cutoff|1.2kHz|90" draws Q-link OLED 1). dfu_guard() filters as in flnet.
//   flsurf [-r] [-p port] [-s switch.conf] handshake.syx
// With -s: hold MAIN + MENU, then MENU again, switches the Force back to stock (docs/DEVICE_SWITCH.md).
#include <alsa/asoundlib.h>
#include <errno.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sys/socket.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "floled.h"
#include "flcmd.h"
#include "combo.h"
#include "flswitch.h"
#include "flseq_run.h"

#define F_SHIFT 0x03   /* MATRIX = the Force's MAIN (held button; name kept from SHIFT) */
#define F_MENU 0x02
static flsw_t sw;
static int sw_ready, sw_armed, sw_menu_led;   // MENU LED value the script last set, restored on cancel
static combo_t sw_combo;

static uint32_t now_ms(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint32_t)(t.tv_sec * 1000u + t.tv_nsec / 1000000u);
}

typedef struct { uint8_t head[5]; int n; int drop; } dfu_guard_t;   // dfu_guard_fn.c (generated from flnet.c)
size_t dfu_guard(dfu_guard_t *g, const uint8_t *in, size_t n, uint8_t *out);

static int find_card(void) {          // the controller's ALSA card, by its id "Force"
    FILE *f = fopen("/proc/asound/cards", "r"); char l[256], id[32]; int n = -1, c;
    if (!f) return -1;
    while (fgets(l, sizeof l, f)) if (sscanf(l, " %d [%31[^] ]", &c, id) == 2 && !strcmp(id, "Force")) n = c;
    fclose(f); return n;
}

static volatile sig_atomic_t stop;
static void on_sig(int s) { (void)s; stop = 1; }
static int raw;

static int send_all(snd_rawmidi_t *o, const uint8_t *b, size_t n) {
    while (n) {                       // rawmidi write may be partial; pace large sysex bursts
        ssize_t w = snd_rawmidi_write(o, b, n > 256 ? 256 : n);
        if (w == -EAGAIN) { usleep(2000); continue; }
        if (w < 0) return (int)w;
        snd_rawmidi_drain(o); b += w; n -= w;
    }
    return 0;
}

static uint8_t *slurp(const char *path, size_t *n) {
    FILE *f = fopen(path, "rb"); if (!f) { perror(path); return NULL; }
    fseek(f, 0, SEEK_END); *n = ftell(f); rewind(f);
    uint8_t *b = malloc(*n); if (fread(b, 1, *n, f) != *n) { fclose(f); free(b); return NULL; }
    fclose(f); return b;
}

// split a buffer of concatenated sysex and send each with a short gap (the controller is not a fan of bursts)
static void send_sysex_file(snd_rawmidi_t *o, const uint8_t *b, size_t n) {
    size_t s = 0;
    for (size_t i = 0; i < n; i++) if (b[i] == 0xF7) { send_all(o, b + s, i - s + 1); usleep(3000); s = i + 1; }
}

typedef struct { snd_rawmidi_t *pub, *priv; } io_t;
static void send_cb(void *ctx, int cable, const uint8_t *b, size_t n) {
    io_t *io = ctx; send_all(cable ? io->priv : io->pub, b, n);
}

// "notemap on|off" from the script: pads become plain notes for MPC tracks, 36 + 8 * row-from-bottom + col (36 = the
// bottom-left pad, the usual drum layout start)
// "notemap keys <base>": melodic layout as the real Force (FINDINGS 21): base + col + 5 * row-from-bottom (rows a 4th
// apart); each pad press is also copied on channel 16 with the pad's own number, for the script's press colours.
static int note_layout, key_base = 36;   // 0 off, 1 grid (drum), 2 keys, 3 scale, 4 lanes
// "notemap lanes <n0> ... <n15>": STEP SEQ. The 16 lane pads (rows 4-7, cols 0-3; lane 0 bottom-left) play note n<lane> on
// channel 15 straight away, at the press velocity, and are copied on channel 16 (the pad's own number) so the script can
// select the lane; every other pad passes unchanged to the script.
static int lane_note[16];
// "notemap lanesel <lane>": the level pads (rows 4-7, cols 4-7; level 1 bottom-left) play lane <lane>'s note at the level's
// velocity (round(127 * level / 16)) on channel 15, copied on channel 16 like the lane pads
static int lane_sel;
// "notemap scale <root note> <12-bit mask of the scale's semitones>": every pad a scale note, the bottom-left pad the
// root, each row starting 3 scale steps above the one below (FINDINGS 21)
static int scale_n, scale_iv[12];
static int scale_note(int fb, int col) {
    int deg = col + 3 * fb, o = deg / scale_n;
    return key_base + 12 * o + scale_iv[deg % scale_n];
}

// "audition <note> <velocity>" from the script: a note-on for the selected track (as a pad press in NOTE mode would be),
// off 250 ms later; sent to the client from the main loop
static int aud_note = -1, aud_vel, aud_on;
static long long aud_off_ms;

// "seq ..." from the script: the STEP SEQ page of any track, through the Clip Bridge on this machine (flseq.h). While it
// is shown ("seq show" .. "seq off") the 64 pads are flseq's: their presses go to it and its colours to the controller.
static int seq_on;
static int seq_sent[64], seq_led[2];          // what the controller shows of the page (-1: unknown, send it)

static void seq_command(const char *args) {
    if (!strncmp(args, "show ", 5) && !seq_on) { seq_on = 1; memset(seq_sent, -1, sizeof seq_sent); seq_led[0] = seq_led[1] = -1; }
    if (!strcmp(args, "off")) seq_on = 0;
    seqrun_command(args);
}

// controller -> client. Sysex from the controller is only replies (heartbeat, identity, config echoes): dropped.
typedef struct { int in_sysex; uint8_t st, m[2]; int mn; } upfilt_t;

static size_t up_filter(upfilt_t *f, const uint8_t *b, size_t n, uint8_t *out) {
    size_t o = 0;
    for (size_t i = 0; i < n; i++) {
        uint8_t c = b[i];
        if (c == 0xF0) { f->in_sysex = 1; continue; }
        if (c == 0xF7) { f->in_sysex = 0; continue; }
        if (f->in_sysex) continue;
        if (c & 0x80) { f->st = c; f->mn = 0; continue; }
        if (!f->st) continue;
        f->m[f->mn++] = c;
        int need = (f->st & 0xF0) == 0xC0 || (f->st & 0xF0) == 0xD0 ? 1 : 2;
        if (f->mn < need) continue;
        f->mn = 0;
        // Q-link knobs (CC 0x10-0x17) arrive as relative steps (1-5 up, 127.. down; device 2026-10-25), MPC's
        // infinite-CC format. Fast turns send steps up to 5, which MPC applies in full (values jumped), so each
        // step is capped at 1 (2026-10-25): MPC's own Q-link handling then behaves like a real Force's knobs.
        uint8_t d0 = f->m[0];
        if ((f->st & 0xF0) == 0xB0 && d0 >= 0x10 && d0 <= 0x17 && need == 2) {
            uint8_t v = f->m[1];
            if (v >= 1 && v <= 63) f->m[1] = 1;
            else if (v >= 65) f->m[1] = 127;
        }
        if (seq_on && (f->st == 0x99 || f->st == 0x89 || f->st == 0xA9) && d0 >= 54 && d0 <= 117) {
            if (f->st != 0xA9) seqrun_pad(d0 - 54, f->st == 0x99 ? f->m[1] : 0);
            continue;
        }
        if (note_layout == 4 && (f->st == 0x99 || f->st == 0x89 || f->st == 0xA9) && d0 >= 54 && d0 <= 117) {
            int i = d0 - 54, fb = 7 - i / 8, col = i % 8;
            if (fb <= 3 && col <= 3) {
                if (f->st != 0xA9) { out[o++] = (uint8_t)((f->st & 0xF0) | 0x0F); out[o++] = d0; out[o++] = f->m[1]; }
                out[o++] = (uint8_t)((f->st & 0xF0) | 0x0E); out[o++] = (uint8_t)lane_note[fb * 4 + col]; out[o++] = f->m[1];
                continue;
            }
            if (fb <= 3) {                                   // a level pad: the selected lane at the level's velocity
                if (f->st == 0xA9) continue;                 // its pressure means nothing here
                int level = fb * 4 + (col - 4) + 1, v = (127 * level + 8) / 16;
                out[o++] = (uint8_t)((f->st & 0xF0) | 0x0F); out[o++] = d0; out[o++] = f->m[1];
                out[o++] = (uint8_t)((f->st & 0xF0) | 0x0E); out[o++] = (uint8_t)lane_note[lane_sel];
                out[o++] = (uint8_t)(f->st == 0x99 && f->m[1] ? v : 0);
                continue;
            }
        } else if (note_layout && (f->st == 0x99 || f->st == 0x89 || f->st == 0xA9) && d0 >= 54 && d0 <= 117) {
            int i = d0 - 54, fb = 7 - i / 8, col = i % 8;
            if (note_layout == 2 || note_layout == 3) {
                int n = note_layout == 3 ? scale_note(fb, col) : key_base + col + 5 * fb;
                if (f->st != 0xA9) {                 // the script's copy: channel 16, the pad's own number
                    out[o++] = (uint8_t)((f->st & 0xF0) | 0x0F); out[o++] = d0; out[o++] = f->m[1];
                }
                d0 = (uint8_t)(n < 0 ? 0 : n > 127 ? 127 : n);
            } else {
                d0 = (uint8_t)(36 + fb * 8 + col);
            }
        }
        out[o++] = f->st; out[o++] = d0;
        if (need == 2) out[o++] = f->m[1];
    }
    return o;
}

// client -> controller, one complete message at a time (after dfu_guard)
typedef struct { uint8_t m[2048]; size_t n; int sysex; } downsplit_t;

static void down_msg(io_t *io, const uint8_t *m, size_t n) {
    if (n >= 4 && m[0] == 0xF0 && m[1] == 0x7D && m[2] == 0x46) {     // text command for flcmd
        char line[600];
        size_t l = n - 4 < sizeof line - 1 ? n - 4 : sizeof line - 1;
        memcpy(line, m + 3, l); line[l] = 0;
        if (!strncmp(line, "notemap ", 8)) {
            if (!strncmp(line + 8, "scale ", 6)) {
                int rn, mask;
                if (sscanf(line + 14, "%d %d", &rn, &mask) == 2) {
                    scale_n = 0;
                    for (int k = 0; k < 12; k++) if (mask & (1 << k)) scale_iv[scale_n++] = k;
                    if (scale_n) { note_layout = 3; key_base = rn; }
                }
                return;
            }
            if (!strncmp(line + 8, "lanesel ", 8)) {
                int l = atoi(line + 16);
                if (l >= 0 && l < 16) lane_sel = l;
                return;
            }
            if (!strncmp(line + 8, "lanes ", 6)) {
                int v[16], k = 0;
                const char *q = line + 14;
                char *e;
                while (k < 16) {
                    long x = strtol(q, &e, 10);
                    if (e == q || x < 0 || x > 127) break;
                    v[k++] = (int)x; q = e;
                }
                if (k == 16) { memcpy(lane_note, v, sizeof v); note_layout = 4; }
                return;
            }
            if (!strncmp(line + 8, "keys", 4)) { note_layout = 2; if (line[12] == ' ') key_base = atoi(line + 13); }
            else note_layout = !strcmp(line + 8, "on");
            return;
        }
        if (!strncmp(line, "seq ", 4)) { seq_command(line + 4); return; }
        if (!strncmp(line, "audition ", 9)) {
            int nn, vv;
            if (sscanf(line + 9, "%d %d", &nn, &vv) == 2 && nn >= 0 && nn < 128) { aud_note = nn; aud_vel = vv < 1 ? 1 : vv > 127 ? 127 : vv; aud_on = 0; }
            return;
        }
        fl_cmd(line, send_cb, io);
        return;
    }
    if (seq_on && n == 12 && m[0] == 0xF0 && m[1] == 0x47 && m[4] == 0x65 && m[7] < 64) return;  // the page owns these pads
    if (n == 3 && m[0] == 0xB0 && m[1] == F_MENU) sw_menu_led = m[2];
    if (m[0] != 0xF0 && (m[0] & 0xF0) <= 0xA0)
        return;                        // notes from MPC (its pad feedback) would be taken as LED commands: drop
    send_all(m[0] == 0xF0 ? io->pub : io->priv, m, n);
    if (m[0] == 0xF0) usleep(3000);
}

static void down_feed(downsplit_t *d, io_t *io, const uint8_t *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        uint8_t c = b[i];
        if (c == 0xF0) { d->sysex = 1; d->n = 0; }
        if (d->sysex) {
            if (d->n < sizeof d->m) d->m[d->n++] = c;
            if (c == 0xF7) { down_msg(io, d->m, d->n); d->sysex = 0; d->n = 0; }
            continue;
        }
        if (c & 0x80) { d->m[0] = c; d->n = 1; continue; }
        if (!d->n) continue;
        d->m[d->n++] = c;
        int need = (d->m[0] & 0xF0) == 0xC0 || (d->m[0] & 0xF0) == 0xD0 ? 2 : 3;
        if ((int)d->n == need) { down_msg(io, d->m, d->n); d->n = 1; }   // keep running status
    }
}

static void sw_led(io_t *io, int v) { uint8_t m[3] = {0xB0, F_MENU, (uint8_t)v}; send_all(io->priv, m, 3); }

static void sw_action(io_t *io, int r) {
    if (r == COMBO_ARMED) { sw_armed = 1; fprintf(stderr, "switch: armed, press MENU to go back to stock\n"); }
    else if (r == COMBO_CANCEL) { sw_armed = 0; sw_led(io, sw_menu_led); fprintf(stderr, "switch: cancelled\n"); }
    else if (r == COMBO_SWITCH) {
        sw_armed = 0; sw_led(io, 3);
        fprintf(stderr, "switch: to stock (%s)\n", flsw_tell_peer(&sw, "stock") ? "the Live III did not answer" : "the Live III too");
        flsw_run_local(&sw, "stock");
    }
}

// the sequencer page to the controller (changed pads only), its lines to the script and its notes to MPC
static void seq_flush(io_t *io, int cl) {
    static flseq_out o;
    seqrun_take(&o);
    if (cl >= 0) {
        for (size_t i = 0; i < o.nscript; i += strlen(o.script + i) + 1) {
            char m[96]; int n = snprintf(m, sizeof m, "\xf0\x7d\x54%s\xf7", o.script + i);
            if (n > 0 && n < (int)sizeof m && write(cl, m, (size_t)n) < 0) return;
        }
        if (o.nmidi && write(cl, o.midi, o.nmidi) < 0) return;
    }
    if (!seq_on || !o.active) return;
    for (int p = 0; p < 64; p++) {
        int key = o.frame[p][0] << 16 | o.frame[p][1] << 8 | o.frame[p][2];
        if (seq_sent[p] == key) continue;
        seq_sent[p] = key;
        char line[32]; snprintf(line, sizeof line, "pad %d %d %d %d", p, o.frame[p][0], o.frame[p][1], o.frame[p][2]);
        fl_cmd(line, send_cb, io);
    }
    int led[2] = {o.left, o.right};
    for (int i = 0; i < 2; i++) {
        if (seq_led[i] == led[i]) continue;
        seq_led[i] = led[i];
        uint8_t m[3] = {0xB0, (uint8_t)(0x72 + i), (uint8_t)led[i]}; send_all(io->priv, m, 3);
    }
}

// complete messages from up_filter: buttons are notes on channel 1, pads on channel 10
static void sw_scan(io_t *io, const uint8_t *o, size_t n) {
    for (size_t i = 0; i + 2 < n; ) {
        uint8_t st = o[i];
        int need = (st & 0xF0) == 0xC0 || (st & 0xF0) == 0xD0 ? 2 : 3;
        if ((st & 0xE0) == 0x80 && ((st & 0x0F) == 0 || (st & 0x0F) == 9)) {
            int down = (st & 0xF0) == 0x90 && o[i + 2] > 0;
            int r = combo_event(&sw_combo, o[i + 1], down, (st & 0x0F) == 0, now_ms());
            if (r) sw_action(io, r);
        }
        i += need;
    }
}

int main(int argc, char **argv) {
    int a = 1, port = 6770, wonly = 0, nolisten = 0;
    for (; a < argc && argv[a][0] == '-'; a++) {
        if (!strcmp(argv[a], "-r")) raw = 1;
        else if (!strcmp(argv[a], "-p") && a + 1 < argc) port = atoi(argv[++a]);
        else if (!strcmp(argv[a], "-W")) wonly = 1;       /* switch listener only: no controller (USB mode, Force side) */
        else if (!strcmp(argv[a], "-N")) nolisten = 1;    /* combo only, do not serve FLSW (the Live III's shim already does) */
        else if (!strcmp(argv[a], "-s") && a + 1 < argc) sw_ready = flsw_load(&sw, argv[++a]) == 0;
        else { fprintf(stderr, "usage: %s [-r] [-p port] [-s switch.conf] [-W] [-N] handshake.syx\n", argv[0]); return 2; }
    }
    if (a >= argc) { fprintf(stderr, "need handshake.syx\n"); return 2; }
    if (wonly) {
        if (!sw_ready) { fprintf(stderr, "-W needs -s switch.conf\n"); return 2; }
        signal(SIGINT, on_sig); signal(SIGTERM, on_sig);
        flsw_listen(&sw); fprintf(stderr, "flsurf: switch listener only (USB mode)\n");
        while (!stop) sleep(1);
        return 0;
    }
    int card = find_card();
    if (card < 0) { fprintf(stderr, "no Force controller card\n"); return 1; }
    char pub[32], priv[32];
    snprintf(pub, sizeof pub, "hw:%d,0,0", card); snprintf(priv, sizeof priv, "hw:%d,0,1", card);
    snd_rawmidi_t *in[2] = {0}, *outp = NULL, *outc = NULL;
    int e;
    if ((e = snd_rawmidi_open(&in[0], &outp, pub, SND_RAWMIDI_NONBLOCK)) < 0 ||
        (e = snd_rawmidi_open(&in[1], &outc, priv, SND_RAWMIDI_NONBLOCK)) < 0) {
        fprintf(stderr, "open controller: %s (is MPC stopped?)\n", snd_strerror(e)); return 1;
    }
    // writes block (paced), reads must not: the flag is shared by the handles of one open, so set both explicitly
    snd_rawmidi_nonblock(outp, 0); snd_rawmidi_nonblock(outc, 0);
    snd_rawmidi_nonblock(in[0], 1); snd_rawmidi_nonblock(in[1], 1);
    signal(SIGINT, on_sig); signal(SIGTERM, on_sig); signal(SIGPIPE, SIG_IGN);
    size_t n; uint8_t *hs = slurp(argv[a], &n); if (!hs) return 1;
    send_sysex_file(outp, hs, n); free(hs);
    fprintf(stderr, "flsurf: controller card %d, handshake sent, port %d\n", card, port);

    int ls = socket(AF_INET, SOCK_STREAM, 0), one = 1, cl = -1;
    int lat = getenv("FLSURF_LAT") != NULL; uint32_t lat_t = 0;
    setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in sa = {.sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_ANY)};
    if (bind(ls, (void *)&sa, sizeof sa) || listen(ls, 1)) { perror("bind"); return 1; }

    io_t io = {outp, outc};
    upfilt_t uf[2]; memset(uf, 0, sizeof uf);
    downsplit_t ds; memset(&ds, 0, sizeof ds);
    dfu_guard_t g; memset(&g, 0, sizeof g);
    time_t last_ping = 0;
    if (sw_ready) { combo_init(&sw_combo, F_SHIFT, F_MENU); if (!nolisten) flsw_listen(&sw); fprintf(stderr, "switch: MAIN + MENU ready\n"); }
    unsigned blink = 0;
    int seq_fd = seqrun_start(getenv("FLSEQ_SOCK") ? getenv("FLSEQ_SOCK") : FLSEQ_SOCK);
    while (!stop) {
        if (sw_ready) {
            int r = combo_tick(&sw_combo, now_ms());
            if (r) sw_action(&io, r);
            if (sw_armed) sw_led(&io, (blink++ & 1) ? 3 : 0);
        }
        if (time(NULL) - last_ping >= 4) {
            static const uint8_t ping[] = {0xF0, 0x47, 0x00, 0x40, 0x52, 0x00, 0x04, 0x31, 0x39, 0x16, 0x40, 0xF7};
            send_all(outp, ping, sizeof ping); last_ping = time(NULL);
        }
        struct pollfd pfd[8]; int np = 0;
        np += snd_rawmidi_poll_descriptors(in[0], pfd + np, 2);
        int c0 = np;
        np += snd_rawmidi_poll_descriptors(in[1], pfd + np, 2);
        int c1 = np;
        pfd[np++] = (struct pollfd){ls, POLLIN, 0};
        if (cl >= 0) pfd[np++] = (struct pollfd){cl, POLLIN, 0};
        int sq = -1;
        if (seq_fd >= 0) { sq = np; pfd[np++] = (struct pollfd){seq_fd, POLLIN, 0}; }
        poll(pfd, np, aud_note >= 0 ? 40 : 200);
        if (sq >= 0) { if (pfd[sq].revents & POLLIN) seq_flush(&io, cl); np--; }
        if (lat && cl >= 0 && now_ms() - lat_t >= 5000) {
            struct tcp_info ti; socklen_t tl = sizeof ti; lat_t = now_ms();
            if (getsockopt(cl, IPPROTO_TCP, TCP_INFO, &ti, &tl) == 0)
                fprintf(stderr, "lat: tcp rtt %u us (var %u), retrans %u, unacked %u\n", ti.tcpi_rtt, ti.tcpi_rttvar, ti.tcpi_total_retrans, ti.tcpi_unacked);
        }
        if (aud_note >= 0 && cl >= 0) {
            uint8_t m[3] = {aud_on ? 0x89 : 0x99, (uint8_t)aud_note, (uint8_t)(aud_on ? 0 : aud_vel)};
            if (!aud_on) { aud_on = 1; aud_off_ms = (long long)now_ms() + 250; if (write(cl, m, 3) < 0) aud_note = -1; }
            else if ((long long)now_ms() >= aud_off_ms) { if (write(cl, m, 3) < 0) {} aud_note = -1; }
        } else if (cl < 0) aud_note = -1;
        for (int i = 0; i < 2; i++) {
            uint8_t b[256], o[400]; ssize_t r;
            while ((r = snd_rawmidi_read(in[i], b, sizeof b)) > 0) {
                if (raw) { fprintf(stderr, "ctl%d:", i); for (ssize_t k = 0; k < r; k++) fprintf(stderr, " %02X", b[k]); fputc('\n', stderr); }
                size_t on = up_filter(&uf[i], b, (size_t)r, o);
                if (sw_ready) sw_scan(&io, o, on);
                if (on && cl >= 0 && lat) for (size_t k = 0; k + 2 < on; k++) if ((o[k] & 0xF0) == 0x90 && o[k + 2]) { fprintf(stderr, "lat: note %u at %u ms\n", o[k + 1], now_ms()); break; }
                if (on && cl >= 0 && write(cl, o, on) < 0) { close(cl); cl = -1; fprintf(stderr, "client gone\n"); }
            }
            if (r < 0 && r != -EAGAIN) { fprintf(stderr, "controller gone (%s)\n", snd_strerror((int)r)); stop = 1; }
        }
        if (pfd[c1].revents & POLLIN) {
            int c = accept(ls, NULL, NULL);
            if (c >= 0) {
                setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
                if (cl >= 0) close(cl);
                cl = c; memset(&ds, 0, sizeof ds); memset(&g, 0, sizeof g);
                seq_command("off"); seqrun_command("hello");
                fprintf(stderr, "client connected\n");
            }
        }
        if (cl >= 0 && np > c1 + 1 && (pfd[c1 + 1].revents & (POLLIN | POLLHUP | POLLERR))) {
            uint8_t b[1024], gb[1024 + 8];
            ssize_t r = read(cl, b, sizeof b);
            if (r <= 0) { close(cl); cl = -1; seq_command("off"); fprintf(stderr, "client gone\n"); continue; }
            if (raw) { fprintf(stderr, "client %zd:", r); for (ssize_t k = 0; k < r && k < 24; k++) fprintf(stderr, " %02X", b[k]); fputc('\n', stderr); }
            down_feed(&ds, &io, gb, dfu_guard(&g, b, (size_t)r, gb));
        }
        (void)c0;
    }
    if (cl >= 0) close(cl);
    close(ls);
    snd_rawmidi_close(in[0]); snd_rawmidi_close(in[1]); snd_rawmidi_close(outp); snd_rawmidi_close(outc);
    return 0;
}
