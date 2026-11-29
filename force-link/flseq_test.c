// Offline test of flseq against a fake bridge: gcc -o t flseq_test.c flseq.c && ./t [mpc-vst-plugins/.../matcher.S]
#include "flseq.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int fails;
static void check(const char *name, int ok) { printf("%-72s %s\n", name, ok ? "ok" : "FAIL"); if (!ok) fails++; }

static char sent[8192], script[4096]; static uint8_t midi[64]; static size_t nmidi;
static int ready = 1, rev = 1, playing_row = 2, playing_state = 4, clip2 = 1;
static char notes2[1024] = "NOTE tick=0 note=36 vel=127 len=120 prob=100\nNOTE tick=480 note=42 vel=19 len=120 prob=100\n";

static int request(void *ctx, const char *cmd, char *r, size_t cap) {
    (void)ctx;
    if (strncmp(cmd, "HELLO", 5) && strcmp(cmd, "TRACKS") && strcmp(cmd, "LIST") && strncmp(cmd, "READ", 4)) { strcat(sent, cmd); strcat(sent, ";"); }
    if (!strcmp(cmd, "HELLO")) snprintf(r, cap, "OK proto=2 fw=x caps=y epoch=7 rev=%d ready=%d cols=3 rows=9 sel_col=0 sel_row=1 seq_mode=0\n", rev, ready);
    else if (!strcmp(cmd, "TRACKS")) snprintf(r, cap, "TRACK col=0 type=plugin name=\"Plugin 001\" plugin=\"Acid-303\"\nTRACK col=1 type=plugin name=\"Plugin 002\" plugin=\"8X8\"\nTRACK col=2 type=drum name=\"Drum 001\" plugin=\"\"\nEND count=3\n");
    else if (!strcmp(cmd, "LIST")) {
        snprintf(r, cap, "CLIP col=0 row=1 state=4 notes=0 len=7680 sel=1\n");
        if (clip2) sprintf(r + strlen(r), "CLIP col=1 row=%d state=%d notes=2 len=15360 sel=0\nCLIP col=1 row=1 state=2 notes=0 len=7680 sel=0\n", playing_row, playing_state);
        strcat(r, "END count=3\n");
    } else if (!strncmp(cmd, "READ 1 2", 8)) snprintf(r, cap, "%sEND count=2\n", notes2);
    else if (!strncmp(cmd, "READ", 4)) snprintf(r, cap, "END count=0\n");
    else snprintf(r, cap, "OK written=1\n");
    return 0;
}
static void to_script(void *c, const char *t) { (void)c; strcat(script, t); strcat(script, ";"); }
static void out_midi(void *c, const uint8_t *m, size_t n) { (void)c; memcpy(midi + nmidi, m, n); nmidi += n; }
static int is(const flseq *s, int pad, int r, int g, int b) { return s->frame[pad][0] == r && s->frame[pad][1] == g && s->frame[pad][2] == b; }
static long long now = 1000;
static void tick(flseq *s) { now += 2000; flseq_tick(s, now); }

int main(int argc, char **argv) {
    static flseq s;
    flseq_init(&s, (flseq_io){request, to_script, out_midi, NULL});
    tick(&s);
    check("the bridge is reported to the script", strstr(script, "avail 1;") != NULL);
    check("plugin names decide drum: Acid-303 no, 8X8 yes, a drum program yes",
          strstr(script, "drum 0 0;") && strstr(script, "drum 1 1;") && strstr(script, "drum 2 1;"));
    script[0] = 0; flseq_command(&s, "hello");
    check("hello repeats availability and the drum list", strstr(script, "avail 1;") && strstr(script, "drum 1 1;"));
    check("the patch list matches exactly", flseq_drum_plugin("Lucky Dip") && flseq_drum_plugin("8W8") && !flseq_drum_plugin("8W8 FX") && !flseq_drum_plugin("Acid-303"));
    flseq_pad(&s, 0, 100);
    check("pads do nothing before the page is shown", !sent[0]);

    script[0] = 0; flseq_command(&s, "show 1 1 0 64 127"); tick(&s);
    check("the playing clip of the Force's track is shown", s.row == 2 && strstr(script, "row 1 2;"));
    check("GM drum notes in the clip: lane 0 is note 36, its step 1 lit", is(&s, 0, 127, 0, 0));
    check("an empty step is the dimmest track colour", is(&s, 1, 0, 1, 1));
    check("two pages for a 4-bar clip", !s.left && s.right);
    check("the selected lane pad (bottom-left) is white", is(&s, 56, 127, 127, 127));
    flseq_pad(&s, 2, 90);
    check("a tap on an empty step writes the lane's note there",
          strstr(sent, "WRITE 1 2 36 480 90 120 100 if_epoch=7;") != NULL);
    check("and lights at once", s.frame[2][0] > 60);
    sent[0] = 0; flseq_pad(&s, 0, 90);
    check("a tap on a set step deletes that step's note", strstr(sent, "DELETE 1 2 36 0 240 if_epoch=7;") && s.nnotes == 2);
    flseq_pad(&s, 48 + 2, 100);                                    // second lane row, third pad: lane 6
    check("a lane pad selects the lane (6 = note 42), no sound unless asked", s.sel == 6 && nmidi == 0);
    tick(&s);
    check("lane 6 shows its note at step 3", s.frame[2][0] > 60 && is(&s, 0, 0, 1, 1));
    flseq_pad(&s, 60, 100);                                        // level 1 (bottom-left of the right half)
    sent[0] = 0; flseq_pad(&s, 4, 100);
    check("a fixed level sets the entry velocity", strstr(sent, "WRITE 1 2 42 960 8 120") != NULL);
    flseq_pad(&s, 60, 100);
    check("the level pad again releases it", s.level == 0);
    flseq_command(&s, "audition 1"); nmidi = 0; flseq_pad(&s, 56, 77); flseq_pad(&s, 56, 0);
    check("audition on a drum track: pad note 36 + lane on channel 15, then off",
          nmidi == 6 && midi[0] == 0x9E && midi[1] == 36 && midi[2] == 77 && midi[3] == 0x8E && midi[4] == 36);
    flseq_command(&s, "page 1"); flseq_command(&s, "page 1"); tick(&s);
    check("paging stops at the clip's end", s.page == 1 && s.left && !s.right);
    sent[0] = 0; flseq_pad(&s, 0, 100);
    check("page 2 writes from bar 3", strstr(sent, " 7680 100 120") != NULL);

    notes2[0] = 0; tick(&s); tick(&s); flseq_pad(&s, 56, 100); sent[0] = 0; flseq_command(&s, "page -1"); flseq_pad(&s, 0, 100);
    check("an empty drum plugin clip uses the patched layout (pad 1 = note 0)", strstr(sent, "WRITE 1 2 0 0 100") != NULL);

    flseq_command(&s, "show 0 3 127 0 0"); flseq_command(&s, "lanes 60 62 64 65 67 69 71 72 74 76 77 79 81 83 84 86"); tick(&s);
    sent[0] = 0; flseq_pad(&s, 56 + 1, 100); flseq_pad(&s, 0, 100);
    check("melodic track: the script's lane notes (lane 1 = 62)", s.row == 1 && strstr(sent, "WRITE 0 1 62 0 100") != NULL);
    flseq_command(&s, "kind drum"); sent[0] = 0; flseq_pad(&s, 5, 100);
    check("kind drum overrides the plugin name", strstr(sent, "WRITE 0 1 1 1200 100") || strstr(sent, "WRITE 0 1 37 1200 100"));

    flseq_command(&s, "colours 0080ff 323232 323232 323232 323232 323232 323232 323232 323232 323232 323232 323232 0080ff 323232 323232 323232");
    check("lane pads take the script's colours (root, other notes); selected white",
          s.sel == 1 && is(&s, 56, 0, 64, 127) && is(&s, 58, 25, 25, 25) && is(&s, 57, 127, 127, 127));
    check("empty steps are the dimmest of the selected lane's colour", is(&s, 20, 1, 1, 1));
    flseq_command(&s, "show 1 1 0 64 127");
    check("another track starts without the last one's colours", !s.have_colours);
    clip2 = 0; script[0] = 0; flseq_command(&s, "show 1 3 0 64 127"); tick(&s);
    check("a track without clips shows the preferred slot", s.row == 3 && !s.has_clip);
    sent[0] = 0; script[0] = 0; flseq_pad(&s, 0, 100);
    check("the first note makes the clip and tells the script", strstr(sent, "WRITE 1 3 ") && strstr(script, "made 1 3;"));
    clip2 = 1; playing_state = 2; flseq_command(&s, "show 1 2 0 64 127"); tick(&s);
    check("stopped clips: the slot asked for is shown", s.row == 2);
    flseq_command(&s, "show 1 1 0 64 127"); tick(&s);
    check("asking for another slot of the same track moves to it", s.row == 1);
    flseq_command(&s, "show 1 2 0 64 127"); tick(&s);
    flseq_command(&s, "clock 1200 12000"); flseq_tick(&s, now);
    check("the playhead is green on the clip's step (tick 1200 = step 6)", is(&s, 5, 0, 127, 0));
    flseq_tick(&s, now += 250);                                    // 480 ticks later at 120 bpm
    check("and moves on at the tempo between the script's messages", is(&s, 7, 0, 127, 0) && !is(&s, 5, 0, 127, 0));
    flseq_command(&s, "clock 15600 12000"); flseq_tick(&s, now);   // clip length 15360: wraps to tick 240
    check("it wraps with the clip", is(&s, 1, 0, 127, 0));
    flseq_command(&s, "clock 7680 12000"); flseq_tick(&s, now);
    check("a playhead on the other page is not drawn", !is(&s, 0, 0, 127, 0));
    flseq_command(&s, "clock 1200 12000"); flseq_tick(&s, now); flseq_tick(&s, now += 1500);
    check("no word from the script for a second: no playhead", !is(&s, 5, 0, 127, 0) && !is(&s, 17, 0, 127, 0));
    flseq_command(&s, "clock 1200 12000"); flseq_command(&s, "clock -1 0"); flseq_tick(&s, now);
    check("stopped: no playhead", !is(&s, 5, 0, 127, 0));
    flseq_command(&s, "off"); sent[0] = 0; flseq_pad(&s, 1, 100);
    check("off: pads do nothing", !sent[0]);
    ready = 0; script[0] = 0; tick(&s);
    check("a bridge that is not ready is reported", strstr(script, "avail 0;") != NULL);

    if (argc > 1) {                                            // every name of mpc-vst-plugins' table is known here
        FILE *f = fopen(argv[1], "r"); char l[256], name[64]; int n = 0, miss = 0;
        while (f && fgets(l, sizeof l, f)) if (sscanf(l, " .asciz \"%63[^\"]\"", name) == 1) { n++; if (!flseq_drum_plugin(name)) { miss++; printf("missing: %s\n", name); } }
        if (f) fclose(f);
        check("every plugin of matcher.S is in the list", n == 10 && !miss);
    }
    puts(fails ? "FAILURES" : "ALL OK");
    return fails != 0;
}
