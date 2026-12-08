/*
 * netboard: the firmware's wireless code as a desktop process. It runs the
 * exact sources the board runs (lib/glance_net for joining, discovery, the
 * handshake and records; lib/glance_proto for packets and drawing) against
 * a real Glance engine over real sockets, with a pseudo-terminal standing in
 * for the USB cable. Only the radio and the ESP32 socket calls differ; they
 * are the thin layer in firmware/src/net.cpp, replaced here by POSIX calls.
 *
 *   netboard [options]
 *     --uid HEX12        board id (default 02c0ffee0001)
 *     --state FILE       where the pairing is kept, like the board's NVS
 *     --pty LINK         USB cable: a pseudo-terminal linked at LINK
 *     --discover ADDR    where "broadcast" queries go (repeatable; default
 *                        255.255.255.255). 127.255.255.255 stays on loopback
 *     --address ADDR     the address the radio gets (default 127.0.0.1)
 *     --network NAME     a network in range (repeatable; default any)
 *     --tap X,Y@S        tap at X,Y every S seconds while online
 *     --seconds N        exit after N seconds
 *     --fb FILE          write the framebuffer (RGB565 big-endian) at exit
 *     --stats S          print a status line every S seconds (default 2)
 * SIGUSR2 pulls or plugs the USB cable; SIGTERM/SIGINT exit with a summary.
 *
 * The packet handling mirrors firmware/src/link.cpp: one handler for both
 * transports; output goes over Wi-Fi when that link is up (never while a
 * host talks over USB), else over USB; NET_JOIN only over USB.
 */
#define _DEFAULT_SOURCE
#define _XOPEN_SOURCE 700
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include "../lib/glance_net/src/gn_crypto.h"
#include "../lib/glance_net/src/gn_net.h"
#include "../lib/glance_proto/src/glance_jpeg.h"
#include "../lib/glance_proto/src/glance_proto.h"

/* ---- options and process state --------------------------------------------- */

static uint8_t uid[6] = {0x02, 0xc0, 0xff, 0xee, 0x00, 0x01};
static const char *state_path, *pty_link, *fb_path;
static uint32_t discover[8];
static int n_discover;
static uint32_t my_address = 0x7F000001;
static const char *networks[8];
static int n_networks;
static int tap_x = -1, tap_y, tap_every = 5;
static double run_seconds = 0, stats_every = 2;

static volatile sig_atomic_t stop_flag, cable_toggle;

static uint32_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint32_t)((uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u);
}

static void say(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    fprintf(stderr, "netboard %02x%02x: ", uid[4], uid[5]);
    vfprintf(stderr, fmt, ap);
    fputc('\n', stderr);
    va_end(ap);
}

/* ---- the board's "NVS" -------------------------------------------------------- */

static bool load_state(gn_config_t *c) {
    if (!state_path) return false;
    FILE *f = fopen(state_path, "rb");
    if (!f) return false;
    bool ok = fread(c, sizeof *c, 1, f) == 1;
    fclose(f);
    return ok && c->ssid[0];
}

static void save_state(const gn_config_t *c) {
    if (!state_path) return;
    if (!c) {
        unlink(state_path);
        return;
    }
    char tmp[1024];
    snprintf(tmp, sizeof tmp, "%s.tmp", state_path);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return;
    ssize_t w = write(fd, c, sizeof *c);
    close(fd);
    if (w == (ssize_t)sizeof *c) rename(tmp, state_path);
}

/* ---- the USB cable (pseudo-terminal) -------------------------------------------- */

static int pty_master = -1, pty_slave = -1;
static bool cable = true;

static void pty_open(void) {
    pty_master = posix_openpt(O_RDWR | O_NOCTTY);
    if (pty_master < 0 || grantpt(pty_master) || unlockpt(pty_master)) {
        perror("pty");
        exit(2);
    }
    const char *name = ptsname(pty_master);
    /* Held open so the master never reads EIO between host sessions. */
    pty_slave = open(name, O_RDWR | O_NOCTTY);
    struct termios t;
    tcgetattr(pty_slave, &t);
    cfmakeraw(&t);
    tcsetattr(pty_slave, TCSANOW, &t);
    fcntl(pty_master, F_SETFL, fcntl(pty_master, F_GETFL) | O_NONBLOCK);
    unlink(pty_link);
    if (symlink(name, pty_link)) {
        perror(pty_link);
        exit(2);
    }
    say("usb: %s linked at %s", name, pty_link);
}

static void usb_write(const uint8_t *d, size_t n) {
    if (pty_master < 0 || !cable) return;
    while (n > 0) {
        ssize_t w = write(pty_master, d, n);
        if (w <= 0) return; /* nobody reading: like a UART with no host */
        d += w;
        n -= (size_t)w;
    }
}

/* ---- radio and sockets (what firmware/src/net.cpp does with the ESP32) ------------- */

static gn_net_t net;
static int udp_fd = -1, tcp_fd = -1;
static bool tcp_dialling;
static bool radio_on;
static uint32_t radio_ready_ms; /* when the "association" completes */
static char join_ssid[GN_SSID_MAX + 1];
static bool changed_flag;

static void close_tcp(void) {
    if (tcp_fd >= 0) close(tcp_fd);
    tcp_fd = -1;
    tcp_dialling = false;
}

static void io_radio_join(void *ctx, const char *ssid, const char *pass) {
    (void)ctx;
    (void)pass;
    snprintf(join_ssid, sizeof join_ssid, "%s", ssid);
    radio_on = true;
    radio_ready_ms = now_ms() + 300;
}

static void io_radio_off(void *ctx) {
    (void)ctx;
    close_tcp();
    if (udp_fd >= 0) close(udp_fd);
    udp_fd = -1;
    radio_on = false;
}

static struct sockaddr_in sa(uint32_t ip, uint16_t port) {
    struct sockaddr_in a;
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_port = htons(port);
    a.sin_addr.s_addr = htonl(ip);
    return a;
}

static bool io_udp_send(void *ctx, uint32_t ip, uint16_t port, const uint8_t *data, size_t len) {
    (void)ctx;
    if (udp_fd < 0) {
        udp_fd = socket(AF_INET, SOCK_DGRAM, 0);
        int yes = 1;
        setsockopt(udp_fd, SOL_SOCKET, SO_BROADCAST, &yes, sizeof yes);
        struct sockaddr_in any = sa(0, 0);
        bind(udp_fd, (struct sockaddr *)&any, sizeof any);
        fcntl(udp_fd, F_SETFL, fcntl(udp_fd, F_GETFL) | O_NONBLOCK);
    }
    /* The one substitution: "broadcast" goes where the test says. */
    int n = ip == GN_BROADCAST ? n_discover : 1;
    for (int i = 0; i < n; i++) {
        struct sockaddr_in to = sa(ip == GN_BROADCAST ? discover[i] : ip, port);
        sendto(udp_fd, data, len, 0, (struct sockaddr *)&to, sizeof to);
    }
    return true;
}

static bool io_tcp_connect(void *ctx, uint32_t ip, uint16_t port) {
    (void)ctx;
    close_tcp();
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return false;
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    int yes = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof yes);
    struct sockaddr_in to = sa(ip, port);
    if (connect(fd, (struct sockaddr *)&to, sizeof to) < 0 && errno != EINPROGRESS) {
        close(fd);
        return false;
    }
    tcp_fd = fd;
    tcp_dialling = true;
    return true;
}

static int io_tcp_write(void *ctx, const uint8_t *data, size_t len) {
    (void)ctx;
    if (tcp_fd < 0) return -1;
    ssize_t n = send(tcp_fd, data, len, MSG_DONTWAIT | MSG_NOSIGNAL);
    if (n >= 0) return (int)n;
    return errno == EAGAIN || errno == EWOULDBLOCK ? 0 : -1;
}

static void io_tcp_close(void *ctx) {
    (void)ctx;
    close_tcp();
}

static void io_random(void *ctx, uint8_t *out, size_t len) {
    (void)ctx;
    FILE *f = fopen("/dev/urandom", "rb");
    if (!f || fread(out, 1, len, f) != len) abort();
    fclose(f);
}

static void net_bytes(const uint8_t *data, size_t len);
static void io_deliver(void *ctx, const uint8_t *data, size_t len) {
    (void)ctx;
    net_bytes(data, len);
}

static void io_changed(void *ctx) {
    (void)ctx;
    changed_flag = true;
}

static const gn_net_io_t io = {NULL,         io_radio_join, io_radio_off, io_udp_send, io_tcp_connect,
                               io_tcp_write, io_tcp_close,  io_random,    io_deliver,  io_changed};

static void poll_radio(void) {
    if (!radio_on || net.radio_up || (int32_t)(now_ms() - radio_ready_ms) < 0) return;
    bool in_range = n_networks == 0;
    for (int i = 0; i < n_networks; i++)
        if (!strcmp(networks[i], join_ssid)) in_range = true;
    if (in_range) {
        say("wifi: joined %s", join_ssid);
        gn_net_radio(&net, true, my_address, now_ms());
    }
}

static void poll_sockets(void) {
    if (udp_fd >= 0) {
        for (;;) {
            uint8_t buf[128];
            struct sockaddr_in from;
            socklen_t fl = sizeof from;
            ssize_t n = recvfrom(udp_fd, buf, sizeof buf, MSG_DONTWAIT, (struct sockaddr *)&from, &fl);
            if (n < 0) break;
            gn_net_udp(&net, ntohl(from.sin_addr.s_addr), ntohs(from.sin_port), buf, (size_t)n, now_ms());
        }
    }
    if (tcp_fd < 0) return;
    if (tcp_dialling) {
        struct pollfd p = {tcp_fd, POLLOUT, 0};
        if (poll(&p, 1, 0) <= 0) return;
        int err = 0;
        socklen_t el = sizeof err;
        getsockopt(tcp_fd, SOL_SOCKET, SO_ERROR, &err, &el);
        tcp_dialling = false;
        if (err) {
            close_tcp();
            gn_net_tcp_closed(&net, now_ms());
        } else {
            gn_net_tcp_connected(&net, now_ms());
        }
        return;
    }
    size_t budget = 16384;
    while (tcp_fd >= 0 && budget > 0) {
        uint8_t buf[1024];
        ssize_t n = recv(tcp_fd, buf, sizeof buf, MSG_DONTWAIT);
        if (n > 0) {
            budget = (size_t)n > budget ? 0 : budget - (size_t)n;
            gn_net_tcp_data(&net, buf, (size_t)n, now_ms());
        } else if (n == 0 || (errno != EAGAIN && errno != EWOULDBLOCK)) {
            close_tcp();
            gn_net_tcp_closed(&net, now_ms());
            return;
        } else {
            return;
        }
    }
}

/* ---- the device: link.cpp's handler ----------------------------------------------- */

static gp_framer_t usb_framer, net_framer;
static uint8_t fb[GP_WIDTH * GP_HEIGHT * 2];
static struct {
    int x, y, w;
    long cursor;
} win;
static unsigned long draws, bad_draws, frames, frames_net, packets, hellos, taps;
static uint32_t usb_heard_ms;
static bool usb_heard, forget_pending, idle = true;
static uint16_t errors_since_ack;
static uint32_t started_ms;

static void put(uint8_t hi, uint8_t lo) {
    int px = win.x + (int)(win.cursor % win.w);
    int py = win.y + (int)(win.cursor / win.w);
    win.cursor++;
    if (px >= GP_WIDTH || py >= GP_HEIGHT) return;
    size_t at = ((size_t)py * GP_WIDTH + (size_t)px) * 2;
    fb[at] = hi;
    fb[at + 1] = lo;
}

static void sink_pixels(void *ctx, const uint8_t *be, size_t n) {
    (void)ctx;
    for (size_t i = 0; i < n; i++) put(be[2 * i], be[2 * i + 1]);
}

static void sink_fill(void *ctx, uint16_t v, size_t n) {
    (void)ctx;
    for (size_t i = 0; i < n; i++) put((uint8_t)(v >> 8), (uint8_t)v);
}

static void link_send(uint8_t type, const uint8_t *payload, size_t len) {
    static uint8_t tx[GP_MAX_ENCODED + 1];
    size_t n = gp_encode_packet(type, payload, len, tx);
    if (!n) return;
    if (gn_net_online(&net) && gn_net_send(&net, tx, n)) return;
    usb_write(tx, n);
}

static void link_log(uint8_t level, const char *text) {
    uint8_t buf[200];
    size_t n = strlen(text);
    if (n > sizeof buf - 1) n = sizeof buf - 1;
    buf[0] = level;
    memcpy(buf + 1, text, n);
    link_send(GP_LOG, buf, n + 1);
}

static void send_info(uint8_t extra) {
    gp_info_t info;
    memset(&info, 0, sizeof info);
    info.protocol = GP_PROTOCOL_VERSION;
    info.fw_major = 0;
    info.fw_minor = 3;
    info.fw_patch = 0;
    info.width = GP_WIDTH;
    info.height = GP_HEIGHT;
    info.panel = 1;
    info.touch = 2;
    memcpy(info.uid, uid, 6);
    info.max_payload = GP_MAX_PAYLOAD;
    info.flags = extra | GP_INFO_WIRELESS | (net.configured ? GP_INFO_WIRELESS_CONFIGURED : 0) | (idle ? GP_INFO_IDLE : 0);
    info.encodings = (1 << GP_ENC_RAW565) | (1 << GP_ENC_RLE565) | (1 << GP_ENC_JPEG) | (1 << GP_ENC_DEFLATE565);
    info.max_baud = 0; /* a pseudo-terminal has no line rate to change */
    info.uptime_ms = now_ms() - started_ms;
    uint8_t p[GP_INFO_SIZE];
    gp_write_info(&info, p);
    link_send(GP_INFO, p, sizeof p);
}

static void send_status(void) {
    uint8_t st[GN_STATUS_MAX];
    link_send(GP_NET_STATUS, st, gn_net_write_status(&net, -48, st));
}

static void handle(const gp_packet_t *p, bool from_net) {
    const uint8_t *b = p->payload;
    packets++;
    switch (p->type) {
    case GP_HELLO:
        hellos++;
        errors_since_ack = 0;
        send_info(0);
        break;
    case GP_DRAW: {
        gp_draw_t d;
        if (!gp_parse_draw(b, p->len, &d)) {
            bad_draws++;
            errors_since_ack++;
            break;
        }
        win.x = d.x;
        win.y = d.y;
        win.w = d.w;
        win.cursor = 0;
        gp_sink_t sink = {NULL, sink_pixels, sink_fill};
        if (d.encoding == GP_ENC_JPEG) {
            static uint8_t buf[GJ_MAX_PIXELS * 2];
            if (!gp_decode_jpeg_draw(&d, buf, &sink)) {
                bad_draws++;
                errors_since_ack++;
                break;
            }
        } else if (d.encoding == GP_ENC_DEFLATE565) {
            static gz_t inflater;
            if (!gp_decode_deflate_draw(&d, &inflater, &sink)) {
                bad_draws++;
                errors_since_ack++;
                break;
            }
        } else {
            gp_decode_draw(&d, &sink);
        }
        if (idle) {
            idle = false;
            send_info(GP_INFO_IDLE);
        }
        draws++;
        break;
    }
    case GP_FRAME_END: {
        if (p->len < 2) break;
        frames++;
        if (from_net) frames_net++;
        uint8_t ack[4];
        gp_wr16(ack, gp_rd16(b));
        gp_wr16(ack + 2, errors_since_ack);
        errors_since_ack = 0;
        link_send(GP_ACK, ack, sizeof ack);
        break;
    }
    case GP_BYE:
        idle = true;
        if (!from_net) usb_heard = false;
        break;
    case GP_SPEED: {
        if (p->len < GP_SPEED_SIZE) break;
        uint8_t reply[GP_SPEED_REPLY_SIZE];
        memcpy(reply, b, 4);
        reply[4] = GP_SPEED_UNSUPPORTED;
        link_send(GP_SPEED_REPLY, reply, sizeof reply);
        break;
    }
    case GP_NET_JOIN: {
        gn_config_t c;
        if (from_net) {
            link_log(1, "network settings can only be changed over USB");
        } else if (gn_parse_join(b, p->len, &c)) {
            save_state(&c);
            gn_net_configure(&net, &c, now_ms());
            char line[80];
            snprintf(line, sizeof line, "network saved; joining %s", c.ssid);
            gn_wipe(&c, sizeof c);
            link_log(0, line);
            say("wifi: paired; joining %s", net.cfg.ssid);
            send_status();
        } else {
            link_log(2, "NET_JOIN rejected: malformed");
        }
        break;
    }
    case GP_NET_FORGET:
        forget_pending = true;
        break;
    case GP_NET_QUERY:
        send_status();
        break;
    default:
        break;
    }
}

static void net_bytes(const uint8_t *data, size_t len) {
    for (size_t i = 0; i < len; i++) {
        gp_packet_t p;
        if (gp_framer_push(&net_framer, data[i], &p) == GP_PACKET) handle(&p, true);
    }
}

static void poll_usb(void) {
    if (pty_master < 0) return;
    uint8_t buf[4096];
    ssize_t n;
    while ((n = read(pty_master, buf, sizeof buf)) > 0) {
        if (!cable) continue; /* bytes into a pulled cable go nowhere */
        for (ssize_t i = 0; i < n; i++) {
            gp_packet_t p;
            if (gp_framer_push(&usb_framer, buf[i], &p) != GP_PACKET) continue;
            if (p.type != GP_BYE) {
                usb_heard = true;
                usb_heard_ms = now_ms();
                gn_net_set_usb_active(&net, true, now_ms());
            }
            handle(&p, false);
        }
    }
}

static void poll_net(void) {
    bool was_online = gn_net_online(&net);
    gn_net_set_usb_active(&net, cable && usb_heard && now_ms() - usb_heard_ms < 5000, now_ms());
    poll_radio();
    poll_sockets();
    gn_net_tick(&net, now_ms());
    if (net.last_dirty) {
        net.last_dirty = false;
        save_state(&net.cfg);
    }
    if (forget_pending) {
        forget_pending = false;
        link_log(0, "network forgotten; Wi-Fi off");
        uint8_t off[GN_STATUS_MAX - GN_SSID_MAX] = {0};
        link_send(GP_NET_STATUS, off, sizeof off);
        save_state(NULL);
        gn_net_configure(&net, NULL, now_ms());
        say("wifi: forgot the network");
    }
    if (was_online && !gn_net_online(&net)) gp_framer_init(&net_framer);
    if (changed_flag) {
        changed_flag = false;
        say("wifi: %s", gn_net_state_name(net.state));
        send_status();
    }
}

static void tap(void) {
    for (int phase = 0; phase <= 2; phase += 2) {
        uint8_t p[9] = {(uint8_t)phase};
        gp_wr16(p + 1, (uint16_t)tap_x);
        gp_wr16(p + 3, (uint16_t)tap_y);
        link_send(GP_TOUCH, p, sizeof p);
    }
    taps++;
}

/* ---- main ------------------------------------------------------------------------- */

static void on_signal(int s) {
    if (s == SIGUSR2) cable_toggle = 1;
    else stop_flag = 1;
}

static uint32_t parse_ip(const char *s) {
    struct in_addr a;
    if (inet_pton(AF_INET, s, &a) != 1) {
        fprintf(stderr, "bad address %s\n", s);
        exit(2);
    }
    return ntohl(a.s_addr);
}

static void report(void) {
    char ip[16];
    gn_ip_string(net.host_ip, ip);
    say("wifi %s%s%s | frames %lu (%lu over wifi) draws %lu bad %lu | connects %lu drops %lu", gn_net_state_name(net.state),
        gn_net_online(&net) ? " host " : "", gn_net_online(&net) ? ip : "", frames, frames_net, draws, bad_draws,
        (unsigned long)net.connects, (unsigned long)net.drops);
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i], *v = i + 1 < argc ? argv[i + 1] : NULL;
        if (!strcmp(a, "--uid") && v) {
            for (int k = 0; k < 6; k++) {
                unsigned x;
                if (sscanf(v + 2 * k, "%2x", &x) != 1) return 2;
                uid[k] = (uint8_t)x;
            }
        } else if (!strcmp(a, "--state") && v) state_path = v;
        else if (!strcmp(a, "--pty") && v) pty_link = v;
        else if (!strcmp(a, "--fb") && v) fb_path = v;
        else if (!strcmp(a, "--discover") && v && n_discover < 8) discover[n_discover++] = parse_ip(v);
        else if (!strcmp(a, "--address") && v) my_address = parse_ip(v);
        else if (!strcmp(a, "--network") && v && n_networks < 8) networks[n_networks++] = v;
        else if (!strcmp(a, "--tap") && v) {
            if (sscanf(v, "%d,%d@%d", &tap_x, &tap_y, &tap_every) < 2) return 2;
        } else if (!strcmp(a, "--seconds") && v) run_seconds = atof(v);
        else if (!strcmp(a, "--stats") && v) stats_every = atof(v);
        else {
            fprintf(stderr, "netboard: unknown option %s (see the comment at the top of netboard.c)\n", a);
            return 2;
        }
        i++;
    }
    if (n_discover == 0) discover[n_discover++] = GN_BROADCAST;
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGUSR2, on_signal);
    signal(SIGPIPE, SIG_IGN);
    started_ms = now_ms();
    gp_framer_init(&usb_framer);
    gp_framer_init(&net_framer);
    if (pty_link) pty_open();

    gn_config_t cfg;
    memset(&cfg, 0, sizeof cfg);
    bool stored = load_state(&cfg);
    gn_net_begin(&net, &io, uid, stored ? &cfg : NULL, now_ms());
    say("board %02x%02x%02x%02x%02x%02x up; firmware 0.3.0 (host build); %s", uid[0], uid[1], uid[2], uid[3], uid[4],
        uid[5], stored ? "paired" : "not paired");
    gn_wipe(&cfg, sizeof cfg);

    uint32_t last_stats = now_ms(), last_tap = now_ms(), last_light = now_ms();
    while (!stop_flag) {
        if (cable_toggle) {
            cable_toggle = 0;
            cable = !cable;
            if (!cable) usb_heard = false;
            gp_framer_init(&usb_framer);
            say("usb: cable %s", cable ? "plugged in" : "pulled");
        }
        struct pollfd fds[3];
        int nf = 0;
        if (pty_master >= 0) fds[nf++] = (struct pollfd){pty_master, POLLIN, 0};
        if (udp_fd >= 0) fds[nf++] = (struct pollfd){udp_fd, POLLIN, 0};
        if (tcp_fd >= 0) fds[nf++] = (struct pollfd){tcp_fd, tcp_dialling ? POLLOUT : POLLIN, 0};
        poll(fds, (nfds_t)nf, 5);
        poll_usb();
        poll_net();
        uint32_t t = now_ms();
        if (t - last_light >= 2000) {
            /* main.cpp reports the light sensor every 2 s: it is also what
             * tells a host the link is alive when the screen is still. */
            last_light = t;
            uint8_t p[2];
            gp_wr16(p, 1234);
            link_send(GP_LIGHT, p, sizeof p);
        }
        if (tap_x >= 0 && gn_net_online(&net) && t - last_tap >= (uint32_t)tap_every * 1000u) {
            last_tap = t;
            tap();
        }
        if (stats_every > 0 && t - last_stats >= (uint32_t)(stats_every * 1000)) {
            last_stats = t;
            report();
        }
        if (run_seconds > 0 && t - started_ms >= (uint32_t)(run_seconds * 1000)) break;
    }
    report();
    printf("frames=%lu frames_wifi=%lu draws=%lu bad_draws=%lu hellos=%lu taps=%lu connects=%lu drops=%lu state=%s\n", frames,
           frames_net, draws, bad_draws, hellos, taps, (unsigned long)net.connects, (unsigned long)net.drops,
           gn_net_state_name(net.state));
    if (fb_path) {
        FILE *f = fopen(fb_path, "wb");
        if (f) {
            fwrite(fb, 1, sizeof fb, f);
            fclose(f);
        }
    }
    if (pty_link) unlink(pty_link);
    gn_net_configure(&net, NULL, now_ms()); /* wipes the key from memory, keeps the state file */
    return 0;
}
