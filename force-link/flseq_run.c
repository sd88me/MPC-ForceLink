// See flseq_run.h.
#include "flseq_run.h"
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define NQ 128
typedef struct { int pad, velocity; char cmd[160]; } ev_t;   // pad < 0: a command
static pthread_mutex_t mtx = PTHREAD_MUTEX_INITIALIZER;
static ev_t q[NQ]; static int qh, qn;
static flseq_out pub;
static int in_pipe[2] = {-1, -1}, out_pipe[2] = {-1, -1};
static flseq seq;

static void push(int pad, int velocity, const char *cmd) {
    pthread_mutex_lock(&mtx);
    if (qn < NQ) {
        ev_t *e = &q[(qh + qn++) % NQ];
        e->pad = pad; e->velocity = velocity;
        snprintf(e->cmd, sizeof e->cmd, "%s", cmd ? cmd : "");
    }
    pthread_mutex_unlock(&mtx);
    if (in_pipe[1] >= 0 && write(in_pipe[1], "x", 1) < 0) {}
}
void seqrun_command(const char *args) { push(-1, 0, args); }
void seqrun_pad(int pad, int velocity) { push(pad, velocity, NULL); }

static void to_script(void *c, const char *text) {
    (void)c; size_t n = strlen(text) + 1;
    pthread_mutex_lock(&mtx);
    if (pub.nscript + n <= sizeof pub.script) { memcpy(pub.script + pub.nscript, text, n); pub.nscript += n; }
    pthread_mutex_unlock(&mtx);
}
static void midi(void *c, const uint8_t *m, size_t n) {
    (void)c;
    pthread_mutex_lock(&mtx);
    if (pub.nmidi + n <= sizeof pub.midi) { memcpy(pub.midi + pub.nmidi, m, n); pub.nmidi += n; }
    pthread_mutex_unlock(&mtx);
}

static void publish(void) {
    static uint8_t last[64][3]; static int la, ll, lr;
    pthread_mutex_lock(&mtx);
    int news = pub.nscript || pub.nmidi || la != seq.active || ll != seq.left || lr != seq.right || memcmp(last, seq.frame, sizeof last);
    memcpy(pub.frame, seq.frame, sizeof pub.frame); memcpy(last, seq.frame, sizeof last);
    pub.active = la = seq.active; pub.left = ll = seq.left; pub.right = lr = seq.right;
    pthread_mutex_unlock(&mtx);
    if (news && write(out_pipe[1], "x", 1) < 0) {}
}

static void *run(void *arg) {
    (void)arg;
    for (;;) {
        struct pollfd p = {in_pipe[0], POLLIN, 0};
        poll(&p, 1, 50);
        char junk[64]; while (read(in_pipe[0], junk, sizeof junk) > 0) {}
        for (;;) {
            ev_t e;
            pthread_mutex_lock(&mtx);
            int have = qn > 0;
            if (have) { e = q[qh]; qh = (qh + 1) % NQ; qn--; }
            pthread_mutex_unlock(&mtx);
            if (!have) break;
            if (e.pad < 0) flseq_command(&seq, e.cmd); else flseq_pad(&seq, e.pad, e.velocity);
            publish();                                       // a press shows before the next poll of the bridge
        }
        struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
        flseq_tick(&seq, (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000);
        publish();
    }
    return NULL;
}

int seqrun_start(const char *sock) {
    static char path[108];
    snprintf(path, sizeof path, "%s", sock);
    if (pipe(in_pipe) || pipe(out_pipe)) return -1;
    for (int i = 0; i < 2; i++) { fcntl(in_pipe[i], F_SETFL, O_NONBLOCK); fcntl(out_pipe[i], F_SETFL, O_NONBLOCK); }
    flseq_init(&seq, (flseq_io){flseq_request_socket, to_script, midi, path});
    pthread_t th;
    if (pthread_create(&th, NULL, run, NULL)) return -1;
    pthread_detach(th);
    return out_pipe[0];
}

void seqrun_take(flseq_out *out) {
    char junk[64]; while (out_pipe[0] >= 0 && read(out_pipe[0], junk, sizeof junk) > 0) {}
    pthread_mutex_lock(&mtx);
    *out = pub; pub.nscript = 0; pub.nmidi = 0;
    pthread_mutex_unlock(&mtx);
}
