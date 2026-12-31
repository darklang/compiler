// loadgen.c - closed-loop HTTP/1.1 keep-alive load: N connections, each sends a batch and waits for every answer.
// usage: loadgen PORT PATH BODYFILE|- CONNECTIONS SECONDS [DEPTH]
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

typedef struct { int fd, pending, received; size_t sent, target; char *in; size_t got, cap; double start; } conn;

static char *req; static size_t reqlen;
static int depth;

// Keep a batch within the compiled server's 100-request connection limit.
static void begin_batch(conn *c) {
  int left = 100 - c->received;
  c->pending = depth < left ? depth : left;
  c->target = reqlen * c->pending;
  c->sent = 0;
}
static double *lat; static size_t nlat, caplat;
static long errors, reconnects;

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }

static int dead;
static int dial(int port) {
  int fd = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK, 0), one = 1;
  if (fd < 0) { dead = 1; return fd; }
  setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
  struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(port) };
  inet_pton(AF_INET, "127.0.0.1", &a.sin_addr);
  connect(fd, (struct sockaddr *)&a, sizeof a);
  return fd;
}

// length of a complete response at the front of buf, or 0
static size_t complete(const char *buf, size_t n) {
  const char *end = memmem(buf, n, "\r\n\r\n", 4);
  if (!end) return 0;
  size_t head = end - buf + 4; long body = 0;
  for (const char *p = buf; p < end; p++)
    if (!strncasecmp(p, "\r\ncontent-length:", 17)) { body = atol(p + 17); break; }
  return n >= head + body ? head + body : 0;
}

int cmp(const void *a, const void *b) { double x = *(double *)a, y = *(double *)b; return x < y ? -1 : x > y; }

int main(int argc, char **argv) {
  if (argc != 6 && argc != 7) { fprintf(stderr, "usage: loadgen PORT PATH BODYFILE|- CONNECTIONS SECONDS [DEPTH]\n"); return 2; }
  signal(SIGPIPE, SIG_IGN);
  int port = atoi(argv[1]), nc = atoi(argv[4]); double secs = atof(argv[5]);
  depth = argc == 7 ? atoi(argv[6]) : 1;
  if (depth < 1 || depth > 16 || nc < 1 || secs <= 0) return 2;
  char *body = NULL; size_t blen = 0;
  if (strcmp(argv[3], "-")) {
    FILE *f = fopen(argv[3], "rb"); fseek(f, 0, SEEK_END); blen = ftell(f); rewind(f);
    body = malloc(blen); if (fread(body, 1, blen, f) != blen) return 2; fclose(f);
  }
  req = malloc((blen + strlen(argv[2]) + 128) * depth);
  reqlen = sprintf(req, "%s %s HTTP/1.1\r\nHost: localhost\r\nContent-Length: %zu\r\n\r\n", blen ? "POST" : "GET", argv[2], blen);
  if (blen) memcpy(req + reqlen, body, blen);
  reqlen += blen;
  for (int i = 1; i < depth; i++) memcpy(req + i * reqlen, req, reqlen);
  int ep = epoll_create1(0);
  conn *cs = calloc(nc, sizeof *cs);
  for (int i = 0; i < nc; i++) {
    begin_batch(&cs[i]);
    cs[i].fd = dial(port); cs[i].cap = 1 << 16; cs[i].in = malloc(cs[i].cap); cs[i].start = now();
    struct epoll_event e = { .events = EPOLLIN | EPOLLOUT, .data.u32 = i };
    epoll_ctl(ep, EPOLL_CTL_ADD, cs[i].fd, &e);
  }
  double t0 = now(), stop = t0 + secs, tick = t0 + 1; long persec = 0; int printed = 0;
  struct epoll_event evs[256];
  while (now() < stop && !dead) {
    int n = epoll_wait(ep, evs, 256, 100);
    for (int k = 0; k < n; k++) {
      conn *c = &cs[evs[k].data.u32];
      if ((evs[k].events & EPOLLOUT) && c->sent < c->target) {
        ssize_t w = write(c->fd, req + c->sent, c->target - c->sent);
        if (w > 0) c->sent += w;
        if (c->sent == c->target) { struct epoll_event e = { .events = EPOLLIN, .data.u32 = evs[k].data.u32 }; epoll_ctl(ep, EPOLL_CTL_MOD, c->fd, &e); }
      }
      if (evs[k].events & (EPOLLIN | EPOLLHUP | EPOLLERR)) {
        if (c->got == c->cap) { c->cap *= 2; c->in = realloc(c->in, c->cap); }
        ssize_t r = read(c->fd, c->in + c->got, c->cap - c->got);
        if (r < 0 && errno == ECONNREFUSED) { dead = 1; break; }
        if (r <= 0 && !(r < 0 && errno == EAGAIN)) {  // closed: reconnect; mid-request it is an error
          if (c->got || c->sent) errors++; else reconnects++; epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL); close(c->fd);
          c->fd = dial(port); c->received = 0; begin_batch(c); c->got = 0; c->start = now();
          struct epoll_event e = { .events = EPOLLIN | EPOLLOUT, .data.u32 = evs[k].data.u32 };
          epoll_ctl(ep, EPOLL_CTL_ADD, c->fd, &e); continue;
        }
        if (r > 0) c->got += r;
        size_t len;
        while ((len = complete(c->in, c->got))) {
          double t = now();
          if (strncmp(c->in, "HTTP/1.1 200", 12)) errors++;
          else {
            if (nlat == caplat) { caplat = caplat ? caplat * 2 : 1 << 16; lat = realloc(lat, caplat * sizeof *lat); }
            lat[nlat++] = t - c->start; persec++;
          }
          if (!printed && memmem(c->in, len, "\r\n\r\n", 4)) { const char *b = memmem(c->in, len, "\r\n\r\n", 4) + 4; fprintf(stderr, "first body: %.*s\n", (int)(len - (b - c->in)) > 80 ? 80 : (int)(len - (b - c->in)), b); printed = 1; }
          int closing = memmem(c->in, len, "onnection: close", 16) != NULL;
          memmove(c->in, c->in + len, c->got - len); c->got -= len;
          c->received++;
          c->pending--;
          if (!closing && c->pending) continue;
          if (c->pending) errors += c->pending;
          if (closing || c->received == 100) c->received = 0;
          begin_batch(c);
          c->start = t;
          struct epoll_event e = { .events = EPOLLIN | EPOLLOUT, .data.u32 = evs[k].data.u32 };
          if (closing) {  // the server ends a connection after its 100th answer
            reconnects++; epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL); close(c->fd);
            c->fd = dial(port); c->got = 0; epoll_ctl(ep, EPOLL_CTL_ADD, c->fd, &e);
          } else epoll_ctl(ep, EPOLL_CTL_MOD, c->fd, &e);
        }
      }
    }
    if (now() >= tick) { printf("tick %.0f %ld\n", tick - t0, persec); fflush(stdout); persec = 0; tick += 1; }
  }
  double el = now() - t0;
  qsort(lat, nlat, sizeof *lat, cmp);
  #define P(q) (nlat ? lat[(size_t)((nlat - 1) * (q))] * 1000 : 0)
  printf("done dead=%d elapsed=%.1f requests=%zu errors=%ld reconnects=%ld rps=%.1f p50_ms=%.2f p99_ms=%.2f p999_ms=%.2f max_ms=%.2f\n", dead, el, nlat, errors, reconnects, nlat / el, P(0.5), P(0.99), P(0.999), P(1.0));
  return 0;
}
