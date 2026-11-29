// See flseq.h.
#include "flseq.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

// The plugins MPC shows with a 16-pad drum layout, from open-mpc/mpc-vst-plugins tools/mpc_patch: the name table in
// matcher.S, gen1/make_patch_gen1.py and gen2/make_patch_gen2.py (NAMES). That table is the source of truth: when a
// plugin is added there, add it here (flseq_test.c compares the two when given the file).
static const char *const DRUM_PLUGINS[] = {"Machinedrum Module", "Machinemodule", "6W6", "8W8", "CW-78", "9W9", "8X8",
                                           "9X9", "TR-MPC", "Lucky Dip"};

int flseq_drum_plugin(const char *p) {
    for (size_t i = 0; i < sizeof DRUM_PLUGINS / sizeof *DRUM_PLUGINS; i++)
        if (!strcmp(p, DRUM_PLUGINS[i])) return 1;
    return 0;
}

void flseq_init(flseq *s, flseq_io io) {
    memset(s, 0, sizeof *s);
    s->io = io; s->kind = -1; s->row = -1; s->clock = -1;
    for (int i = 0; i < 16; i++) s->lanes[i] = 48 + i;
    for (int i = 0; i < 64; i++) s->held_note[i] = -1;
    memset(s->drum, -1, sizeof s->drum);
}

static int ask(flseq *s, const char *cmd) {          // 0 = a reply that is not ERR
    if (s->io.request(s->io.ctx, cmd, s->reply, sizeof s->reply)) return -1;
    return strncmp(s->reply, "ERR", 3) ? 0 : 1;
}

static int field(const char *line, const char *key, long *v) {      // " key=<number>" within one line
    size_t k = strlen(key);
    for (const char *p = line; *p && *p != '\n'; p++)
        if (!strncmp(p, key, k) && p[k] == '=' && (p == line || p[-1] == ' ')) { *v = strtol(p + k + 1, NULL, 10); return 1; }
    return 0;
}

static const char *next_line(const char *p) { p = strchr(p, '\n'); return p ? p + 1 : NULL; }

static void send_drum(flseq *s, int col) {
    char m[32]; snprintf(m, sizeof m, "drum %d %d", col, s->drum[col] > 0);
    s->io.to_script(s->io.ctx, m);
}

static void send_avail(flseq *s) { s->io.to_script(s->io.ctx, s->avail ? "avail 1" : "avail 0"); }

static void read_tracks(flseq *s) {
    if (ask(s, "TRACKS")) return;
    signed char now[FLSEQ_MAX_TRACKS]; memset(now, -1, sizeof now);
    for (const char *p = s->reply; p; p = next_line(p)) {
        long c;
        if (strncmp(p, "TRACK ", 6) || !field(p, "col", &c) || c < 0 || c >= FLSEQ_MAX_TRACKS) continue;
        const char *end = strchr(p, '\n'); if (!end) end = p + strlen(p);
        const char *t = strstr(p, " type="), *pl = strstr(p, " plugin=\"");
        now[c] = 0;
        if (t && t < end && !strncmp(t + 6, "drum", 4)) now[c] = 2;
        else if (pl && pl < end) {
            char name[64]; pl += 9;
            const char *q = memchr(pl, '"', (size_t)(end - pl));
            size_t n = q ? (size_t)(q - pl) : 0;
            if (n < sizeof name) { memcpy(name, pl, n); name[n] = 0; now[c] = (signed char)flseq_drum_plugin(name); }
        }
    }
    for (int c = 0; c < FLSEQ_MAX_TRACKS; c++)
        if (now[c] != s->drum[c]) { s->drum[c] = now[c]; if (now[c] >= 0) send_drum(s, c); }
}

static int is_drum(const flseq *s) {
    return s->kind >= 0 ? s->kind : s->col >= 0 && s->col < FLSEQ_MAX_TRACKS && s->drum[s->col] > 0;
}

// the note a lane plays. Drum plugins with the patched layout: MPC pad n sends note n-1, so lanes are notes 0-15,
// unless the clip's drum notes are at 36-51 (entered the General MIDI way); a drum program's pads are 36-51
static int lane_note(const flseq *s, int lane) {
    if (!is_drum(s)) return s->lanes[lane];
    if (s->col >= 0 && s->col < FLSEQ_MAX_TRACKS && s->drum[s->col] == 2) return 36 + lane;
    int low = 0, gm = 0;
    for (int i = 0; i < s->nnotes; i++) {
        if (s->notes[i].note < 16) low = 1;
        else if (s->notes[i].note >= 36 && s->notes[i].note < 52) gm = 1;
    }
    return (gm && !low ? 36 : 0) + lane;
}

static int step_velocity(const flseq *s, int step) {           // 0 = no note of the selected lane starts in the step
    int note = lane_note(s, s->sel), t = s->page * FLSEQ_PAGE + step * FLSEQ_STEP, v = 0;
    for (int i = 0; i < s->nnotes; i++)
        if (s->notes[i].note == note && s->notes[i].tick >= t && s->notes[i].tick < t + FLSEQ_STEP && s->notes[i].vel > v)
            v = s->notes[i].vel;
    return v;
}

static int pages(const flseq *s) { return s->has_clip && s->len > 0 ? (s->len + FLSEQ_PAGE - 1) / FLSEQ_PAGE : 1; }

static void set(flseq *s, int pad, int r, int g, int b) {
    s->frame[pad][0] = (uint8_t)r; s->frame[pad][1] = (uint8_t)g; s->frame[pad][2] = (uint8_t)b;
}

static void vel_colour(flseq *s, int pad, int v) {            // the real Force's step colour (FINDINGS 23), 7-bit
    set(s, pad, 67 + 60 * v / 127, 59 * (127 - v) / 127, 0);
}

static void paint(flseq *s) {
    int base[3];                              // empty steps: the selected lane pad's colour, else the track's
    for (int k = 0; k < 3; k++) base[k] = s->have_colours ? s->lane_rgb[s->sel][k] : s->rgb[k];
    int m = base[0] > base[1] ? base[0] : base[1]; if (base[2] > m) m = base[2];
    if (s->page >= pages(s)) s->page = pages(s) - 1;
    for (int st = 0; st < 32; st++) {
        int v = step_velocity(s, st);
        if (s->has_clip && s->len > 0 && s->page * FLSEQ_PAGE + st * FLSEQ_STEP >= s->len) set(s, st, 0, 0, 0);
        else if (v) vel_colour(s, st, v);
        else if (m <= 0) set(s, st, 1, 1, 1);
        else set(s, st, base[0] * 2 >= m, base[1] * 2 >= m, base[2] * 2 >= m);          // the dimmest light of the colour
    }
    for (int i = 0; i < 16; i++) {
        int row = 7 - i / 4, lane = row * 8 + i % 4, level = row * 8 + 4 + i % 4;
        if (i == s->sel) set(s, lane, 127, 127, 127);
        else if (s->have_colours) set(s, lane, s->lane_rgb[i][0], s->lane_rgb[i][1], s->lane_rgb[i][2]);
        else set(s, lane, s->rgb[0] / 4, s->rgb[1] / 4, s->rgb[2] / 4);
        if (s->level == i + 1) set(s, level, 127, 127, 127);
        else vel_colour(s, level, (127 * (i + 1) + 8) / 16);
    }
    if (s->clock >= 0 && s->has_clip && s->len > 0 && s->now - s->clock_at < 1000) {   // silent script: no playhead
        long long t = s->clock + (s->now - s->clock_at) * s->bpm100 * 960 / 6000000;
        long long st = t % s->len / FLSEQ_STEP - s->page * 32;
        if (st >= 0 && st < 32) set(s, (int)st, 0, 127, 0);                               // green, as the real Force
    }
    s->left = s->page > 0; s->right = s->page + 1 < pages(s);
}

// which clip of the track the page shows: the playing one, else a queued one, else the one shown, the preferred row,
// the first; a project in sequence mode shows the sequence (row 0)
static int rank(long state) { return state == 4 || state == 5 || (state >= 7 && state <= 11) ? 2 : state == 3 || state == 6 ? 1 : 0; }

static void read_clip(flseq *s) {
    if (ask(s, "LIST")) return;
    int best = -1, best_rank = 0, first = -1, have_shown = 0, have_pref = 0;
    long len_of[128]; memset(len_of, -1, sizeof len_of);
    for (const char *p = s->reply; p; p = next_line(p)) {
        long c, r, st = 0, len = 0;
        if (strncmp(p, "CLIP ", 5) || !field(p, "col", &c) || c != s->col || !field(p, "row", &r) || r < 0 || r >= 128) continue;
        field(p, "state", &st); field(p, "len", &len);
        len_of[r] = len;
        if (r == 0) continue;
        if (rank(st) > best_rank) { best_rank = rank(st); best = (int)r; }
        if (first < 0 || r < first) first = (int)r;
        if (r == s->row) have_shown = 1;
        if (r == s->pref_row) have_pref = 1;
    }
    int row = s->seq_mode ? 0 : best >= 0 ? best : have_shown ? s->row : have_pref ? s->pref_row : first >= 0 ? first :
              s->pref_row > 0 ? s->pref_row : 1;
    // an empty slot the user is on stays the one shown until something plays
    if (!s->seq_mode && best < 0 && s->row > 0 && s->row == s->pref_row) row = s->row;
    if (row != s->row) {
        s->row = row; s->page = 0;
        char m[40]; snprintf(m, sizeof m, "row %d %d", s->col, row); s->io.to_script(s->io.ctx, m);
    }
    s->has_clip = len_of[row] >= 0; s->len = s->has_clip ? (int)len_of[row] : 0;
    s->nnotes = 0;
    if (!s->has_clip) return;
    char cmd[40]; snprintf(cmd, sizeof cmd, "READ %d %d", s->col, row);
    if (ask(s, cmd)) return;
    for (const char *p = s->reply; p && s->nnotes < FLSEQ_MAX_NOTES; p = next_line(p)) {
        long t, n, v;
        if (strncmp(p, "NOTE ", 5) || !field(p, "tick", &t) || !field(p, "note", &n) || !field(p, "vel", &v)) continue;
        s->notes[s->nnotes++] = (flseq_note){(int)t, (int)n, (int)v};
    }
}

static void hello(flseq *s) {
    int ok = !ask(s, "HELLO");
    long ready = 0, epoch = 0, rev = 0, mode = 0;
    if (ok) { field(s->reply, "ready", &ready); field(s->reply, "epoch", &epoch); field(s->reply, "rev", &rev); field(s->reply, "seq_mode", &mode); }
    int avail = ok && ready;
    if (avail && ((unsigned)epoch != s->epoch || (unsigned)rev != s->rev)) s->next_clip = 0;
    if (avail && (unsigned)epoch != s->epoch) { memset(s->drum, -1, sizeof s->drum); s->next_tracks = 0; s->row = -1; }
    s->epoch = (unsigned)epoch; s->rev = (unsigned)rev; s->seq_mode = (int)mode;
    if (avail != s->avail) { s->avail = avail; send_avail(s); s->next_tracks = 0; }
}

void flseq_tick(flseq *s, long long now) {
    s->now = now;
    if (now >= s->next_hello) { hello(s); s->next_hello = now + (s->active ? 150 : s->avail ? 1000 : 3000); }
    if (s->avail && now >= s->next_tracks) { read_tracks(s); s->next_tracks = now + 1500; }
    if (s->avail && s->active && now >= s->next_clip) { read_clip(s); s->next_clip = now + 1000; }
    if (s->active) paint(s);
}

static void audition_off(flseq *s, int pad) {
    if (s->held_note[pad] < 0) return;
    uint8_t m[3] = {0x8E, (uint8_t)s->held_note[pad], 0};
    s->held_note[pad] = -1;
    s->io.midi(s->io.ctx, m, 3);
}

static void audition(flseq *s, int pad, int velocity) {
    if (!s->audition) return;
    // drum tracks: the script maps note 36 + lane on this channel to MPC's pad `lane`, so MPC plays its own pad
    uint8_t m[3] = {0x9E, (uint8_t)(is_drum(s) ? 36 + s->sel : s->lanes[s->sel]), (uint8_t)velocity};
    audition_off(s, pad);
    s->held_note[pad] = m[1];
    s->io.midi(s->io.ctx, m, 3);
}

static void toggle_step(flseq *s, int step, int velocity) {
    int note = lane_note(s, s->sel), t = s->page * FLSEQ_PAGE + step * FLSEQ_STEP;
    if (s->row < 0 || (s->has_clip && s->len > 0 && t >= s->len)) return;
    char cmd[120];
    if (step_velocity(s, step)) {
        snprintf(cmd, sizeof cmd, "DELETE %d %d %d %d %d if_epoch=%u", s->col, s->row, note, t, t + FLSEQ_STEP, s->epoch);
        if (ask(s, cmd)) { fprintf(stderr, "seq: %s -> %.80s\n", cmd, s->reply); return; }
        int k = 0;
        for (int i = 0; i < s->nnotes; i++)
            if (!(s->notes[i].note == note && s->notes[i].tick >= t && s->notes[i].tick < t + FLSEQ_STEP)) s->notes[k++] = s->notes[i];
        s->nnotes = k;
    } else {
        int v = s->level ? (127 * s->level + 8) / 16 : velocity;
        snprintf(cmd, sizeof cmd, "WRITE %d %d %d %d %d %d 100 if_epoch=%u", s->col, s->row, note, t, v, FLSEQ_STEP / 2, s->epoch);
        if (ask(s, cmd)) { fprintf(stderr, "seq: %s -> %.80s\n", cmd, s->reply); return; }
        if (s->nnotes < FLSEQ_MAX_NOTES) s->notes[s->nnotes++] = (flseq_note){t, note, v};
        if (!s->has_clip && s->row > 0) {                    // the write made the clip: the script may launch it
            char m[40]; snprintf(m, sizeof m, "made %d %d", s->col, s->row); s->io.to_script(s->io.ctx, m);
            s->has_clip = 1; s->len = 0;
        }
    }
    s->next_clip = 0; s->next_hello = 0;                     // read back at once
}

void flseq_pad(flseq *s, int pad, int velocity) {
    if (!s->active || !s->avail || pad < 0 || pad > 63) return;
    if (!velocity) { audition_off(s, pad); return; }
    int row = pad / 8, col = pad % 8, i = (7 - row) * 4 + col % 4;
    if (row < 4) toggle_step(s, pad, velocity);
    else if (col < 4) { s->sel = i; audition(s, pad, velocity); }
    else { s->level = s->level == i + 1 ? 0 : i + 1; audition(s, pad, (127 * (i + 1) + 8) / 16); }
    paint(s);
}

void flseq_command(flseq *s, const char *a) {
    int v[16];
    if (!strcmp(a, "hello")) {
        send_avail(s);
        for (int c = 0; c < FLSEQ_MAX_TRACKS; c++) if (s->drum[c] >= 0) send_drum(s, c);
    } else if (!strcmp(a, "off")) {
        for (int p = 0; p < 64; p++) audition_off(s, p);
        s->active = 0;
    } else if (sscanf(a, "show %d %d %d %d %d", &v[0], &v[1], &v[2], &v[3], &v[4]) == 5 && v[0] >= 0 && v[0] < FLSEQ_MAX_TRACKS) {
        if (!s->active || v[0] != s->col) {                  // another track: nothing of the old one may show
            for (int p = 0; p < 64; p++) audition_off(s, p);
            s->row = -1; s->page = 0; s->nnotes = 0; s->has_clip = 0; s->len = 0; s->kind = -1; s->have_colours = 0; s->clock = -1;
        } else if (v[1] != s->pref_row) {                    // another slot asked for: choose again
            s->row = -1; s->page = 0; s->nnotes = 0; s->has_clip = 0; s->len = 0;
        }
        s->active = 1; s->col = v[0]; s->pref_row = v[1];
        for (int k = 0; k < 3; k++) s->rgb[k] = v[2 + k] & 127;
        s->next_hello = 0; s->next_clip = 0;
    } else if (!strncmp(a, "lanes ", 6)) {
        const char *q = a + 6; char *e; int k = 0;
        while (k < 16) { long x = strtol(q, &e, 10); if (e == q || x < 0 || x > 127) break; v[k++] = (int)x; q = e; }
        if (k == 16) memcpy(s->lanes, v, sizeof v);
    } else if (!strncmp(a, "colours ", 8)) {                     // 16 x RRGGBB (8-bit), lane 0 first
        const char *q = a + 8; char *e; int k = 0; uint8_t c[16][3];
        while (k < 16) {
            unsigned long x = strtoul(q, &e, 16);
            if (e == q || x > 0xFFFFFF) break;
            c[k][0] = (x >> 16 & 255) / 2; c[k][1] = (x >> 8 & 255) / 2; c[k][2] = (x & 255) / 2; k++; q = e;
        }
        if (k == 16) { memcpy(s->lane_rgb, c, sizeof c); s->have_colours = 1; }
    } else if (!strncmp(a, "page ", 5)) {
        int p = s->page + atoi(a + 5);
        if (p >= 0 && p < pages(s)) s->page = p;
    } else if (!strncmp(a, "kind ", 5)) {
        s->kind = !strcmp(a + 5, "drum") ? 1 : !strcmp(a + 5, "melodic") ? 0 : -1;
    } else if (!strncmp(a, "audition ", 9)) {
        s->audition = atoi(a + 9) != 0;
    } else if (!strncmp(a, "clock ", 6)) {                       // "clock <ticks since the clip started> <bpm x 100>"
        long long t; int bpm;
        if (sscanf(a + 6, "%lld %d", &t, &bpm) == 2) { s->clock = t < 0 ? -1 : t; s->bpm100 = bpm; s->clock_at = s->now; }
    }
    if (s->active) paint(s);
}

int flseq_request_socket(void *path, const char *cmd, char *reply, size_t cap) {
    static int fd = -1;
    for (int attempt = 0; attempt < 2; attempt++) {
        if (fd < 0) {
            struct sockaddr_un a = {.sun_family = AF_UNIX};
            strncpy(a.sun_path, path, sizeof a.sun_path - 1);
            struct timeval tv = {3, 0};                      // the bridge gives MPC's UI thread 2 s
            fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
            if (fd < 0) return -1;
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
            if (connect(fd, (void *)&a, sizeof a)) { close(fd); fd = -1; return -1; }
        }
        char line[160];
        int n = snprintf(line, sizeof line, "%s\n", cmd);
        int multi = !strcmp(cmd, "TRACKS") || !strcmp(cmd, "LIST") || !strncmp(cmd, "READ ", 5);
        size_t got = 0;
        if (send(fd, line, (size_t)n, MSG_NOSIGNAL) == n) {
            while (got + 1 < cap) {
                ssize_t r = recv(fd, reply + got, cap - 1 - got, 0);
                if (r <= 0) break;
                got += (size_t)r; reply[got] = 0;
                if (reply[got - 1] != '\n') continue;
                const char *last = reply + got - 1;
                while (last > reply && last[-1] != '\n') last--;
                if (!multi || !strncmp(last, "END", 3) || !strncmp(last, "ERR", 3)) return 0;
            }
        }
        close(fd); fd = -1;                                  // MPC restarted, or a reply that never ended
        if (strncmp(cmd, "HELLO", 5)) return -1;             // only the harmless request is sent again
    }
    return -1;
}
