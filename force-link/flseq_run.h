// flseq on its own thread (a bridge request can wait seconds on MPC's UI thread; the pads must not). flsurf's main loop
// hands it commands and pad presses, and collects the page and what to send to the script and to MPC.
#ifndef FLSEQ_RUN_H
#define FLSEQ_RUN_H
#include "flseq.h"

typedef struct {
    uint8_t frame[64][3]; int active, left, right;
    char script[8192]; size_t nscript;       // lines for the script, each ending in '\0'
    uint8_t midi[512]; size_t nmidi;         // plain MIDI for MPC
} flseq_out;

int seqrun_start(const char *sock);          // starts the thread; returns a descriptor that polls readable on news (-1: no)
void seqrun_command(const char *args);       // "seq <args>" from the script
void seqrun_pad(int pad, int velocity);
void seqrun_take(flseq_out *out);            // the current page, and the queued lines / MIDI (taken once)
#endif
