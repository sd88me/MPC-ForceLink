// flseq: a STEP SEQ page that edits any track's clip, through the MPC Clip Bridge addin's socket on the Live III
// (github.com/stampman3000-jpg/mpc-clip-bridge, docs/PROTOCOL.md there). flsurf owns the 64 pads while it is shown;
// the controller script picks the track, the lanes and the page. Pure logic: all I/O goes through the callbacks, so it
// is tested offline against a fake bridge (flseq_test.c). Not thread safe: one thread calls it.
#ifndef FLSEQ_H
#define FLSEQ_H
#include <stddef.h>
#include <stdint.h>

#define FLSEQ_SOCK "/run/mpc-ext.sock"
#define FLSEQ_STEP 240                       // 16th note at 960 PPQ
#define FLSEQ_PAGE (32 * FLSEQ_STEP)         // two bars of 4/4
#define FLSEQ_MAX_NOTES 2048
#define FLSEQ_MAX_TRACKS 128
#define FLSEQ_REPLY (160 * 1024)

typedef struct {
    // one command to the bridge, the whole reply (one OK / ERR line, or lines up to END) into reply; 0 = got it
    int (*request)(void *ctx, const char *cmd, char *reply, size_t cap);
    void (*to_script)(void *ctx, const char *text);              // a line for the controller script
    void (*midi)(void *ctx, const uint8_t *m, size_t n);         // plain MIDI to MPC (lane audition)
    void *ctx;
} flseq_io;

typedef struct { int tick, note, vel; } flseq_note;

typedef struct {
    flseq_io io;
    // what the script asked for
    int active, col, pref_row, rgb[3], lanes[16], kind /* -1 auto, 0 melodic, 1 drum */, audition;
    int have_colours; uint8_t lane_rgb[16][3];  // the lane pads as the script colours them (note / drum pad layout), 7-bit
    // what the bridge says
    int avail; unsigned epoch, rev; int seq_mode;
    signed char drum[FLSEQ_MAX_TRACKS];      // -1 no track, 0 melodic, 1 drum plugin, 2 drum program
    // the shown clip
    int row, has_clip, len, nnotes; flseq_note notes[FLSEQ_MAX_NOTES];
    // page state
    int page, sel, level /* fixed velocity level 1-16, 0 = the press's velocity */;
    int held_note[64];                       // audition: note sounding from this pad, -1 none
    long long next_hello, next_clip, next_tracks;
    // playhead: the shown clip's position as the script last gave it, carried on from there at the tempo
    long long now, clock_at, clock; int bpm100;   // clock: ticks since the clip started, -1 none
    // output
    uint8_t frame[64][3]; int left, right;
    char reply[FLSEQ_REPLY];
} flseq;

void flseq_init(flseq *s, flseq_io io);
void flseq_command(flseq *s, const char *args);              // the script's "seq <args>"
void flseq_pad(flseq *s, int pad /* 0-63, 0 top-left */, int velocity /* 0 = release */);
void flseq_tick(flseq *s, long long now_ms);                 // polls the bridge, refreshes the frame
int flseq_drum_plugin(const char *plugin);                   // one of mpc-vst-plugins' 16-pad drum layout plugins
int flseq_request_socket(void *path /* const char * */, const char *cmd, char *reply, size_t cap);
#endif
