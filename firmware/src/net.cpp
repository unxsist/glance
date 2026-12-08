// The thin ESP32 layer under gn_net: radio, lwIP sockets, randomness and
// NVS. Everything here is a direct platform call; the decisions are made in
// lib/glance_net/src/gn_net.c (see net.h).
#include "net.h"

#include <Arduino.h>
#include <Preferences.h>
#include <WiFi.h>
#include <esp_mac.h>
#include <esp_random.h>
#include <lwip/sockets.h>

#include "gn_crypto.h"

static gn_net_t machine;
static void (*deliver_fn)(const uint8_t *, size_t);
static int udp_fd = -1;
static int tcp_fd = -1;
static bool tcp_dialling = false;
static bool radio_on = false;
static bool changed = false;
static uint32_t udp_ip = 0;  // the board address the UDP socket was made for

static const char *kNamespace = "glancenet";

// ---- NVS --------------------------------------------------------------------

static bool load(gn_config_t *c) {
    Preferences p;
    if (!p.begin(kNamespace, true)) return false;
    memset(c, 0, sizeof *c);
    bool ok = p.getBytes("key", c->key, GN_KEY_SIZE) == GN_KEY_SIZE;
    String ssid = p.getString("ssid", "");
    String pass = p.getString("pass", "");
    ok = ok && ssid.length() > 0 && ssid.length() <= GN_SSID_MAX && pass.length() <= GN_PASS_MAX;
    if (ok) {
        strncpy(c->ssid, ssid.c_str(), GN_SSID_MAX);
        strncpy(c->pass, pass.c_str(), GN_PASS_MAX);
        c->port = p.getUShort("port", GN_PORT);
        uint8_t hints[4 * GN_MAX_HINTS];
        size_t n = p.getBytes("hints", hints, sizeof hints);
        c->n_hints = (uint8_t)(n / 4);
        for (uint8_t i = 0; i < c->n_hints; i++) {
            c->hints[i] = ((uint32_t)hints[4 * i] << 24) | ((uint32_t)hints[4 * i + 1] << 16) |
                          ((uint32_t)hints[4 * i + 2] << 8) | hints[4 * i + 3];
        }
        c->last_ip = p.getULong("lastip", 0);
        c->last_port = p.getUShort("lastport", 0);
    }
    // Arduino Strings are on the heap; overwrite the password copy.
    for (unsigned i = 0; i < pass.length(); i++) pass.setCharAt(i, 0);
    p.end();
    if (!ok) gn_wipe(c, sizeof *c);
    return ok;
}

static void save(const gn_config_t *c) {
    Preferences p;
    if (!p.begin(kNamespace, false)) return;
    p.clear();
    p.putString("ssid", c->ssid);
    p.putString("pass", c->pass);
    p.putBytes("key", c->key, GN_KEY_SIZE);
    p.putUShort("port", c->port);
    uint8_t hints[4 * GN_MAX_HINTS];
    for (uint8_t i = 0; i < c->n_hints; i++) {
        hints[4 * i] = (uint8_t)(c->hints[i] >> 24);
        hints[4 * i + 1] = (uint8_t)(c->hints[i] >> 16);
        hints[4 * i + 2] = (uint8_t)(c->hints[i] >> 8);
        hints[4 * i + 3] = (uint8_t)c->hints[i];
    }
    if (c->n_hints) p.putBytes("hints", hints, 4u * c->n_hints);
    p.end();
}

static void save_last_host(uint32_t ip, uint16_t port) {
    Preferences p;
    if (!p.begin(kNamespace, false)) return;
    p.putULong("lastip", ip);
    p.putUShort("lastport", port);
    p.end();
}

static void erase() {
    Preferences p;
    if (!p.begin(kNamespace, false)) return;
    p.clear();
    p.end();
}

// ---- sockets ------------------------------------------------------------------

static sockaddr_in addr(uint32_t ip, uint16_t port) {
    sockaddr_in a = {};
    a.sin_family = AF_INET;
    a.sin_port = htons(port);
    a.sin_addr.s_addr = htonl(ip);
    return a;
}

static void close_udp() {
    if (udp_fd >= 0) close(udp_fd);
    udp_fd = -1;
}

static void close_tcp() {
    if (tcp_fd >= 0) close(tcp_fd);
    tcp_fd = -1;
    tcp_dialling = false;
}

static bool open_udp() {
    if (udp_fd >= 0) return true;
    int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) return false;
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, sizeof yes);
    sockaddr_in any = addr(0, 0);
    if (bind(fd, (sockaddr *)&any, sizeof any) < 0) {
        close(fd);
        return false;
    }
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK);
    udp_fd = fd;
    return true;
}

// ---- gn_net_io_t ----------------------------------------------------------------

static void io_radio_join(void *, const char *ssid, const char *pass) {
    if (!radio_on) {
        WiFi.persistent(false);  // the credentials live in our namespace only
        char host[16];
        uint8_t mac[6];
        esp_efuse_mac_get_default(mac);
        snprintf(host, sizeof host, "glance-%02x%02x", mac[4], mac[5]);
        WiFi.setHostname(host);
        WiFi.mode(WIFI_STA);
        // Modem sleep adds up to a beacon interval (100 ms) to every packet
        // the host sends; a display wants them now.
        WiFi.setSleep(false);
        WiFi.setAutoReconnect(false);  // gn_net decides when to retry
        radio_on = true;
    } else {
        WiFi.disconnect(false);
    }
    WiFi.begin(ssid, pass[0] ? pass : nullptr);
}

static void io_radio_off(void *) {
    close_tcp();
    close_udp();
    if (radio_on) {
        WiFi.disconnect(true);
        WiFi.mode(WIFI_OFF);  // stops and deinitialises the driver
        radio_on = false;
    }
}

static bool io_udp_send(void *, uint32_t ip, uint16_t port, const uint8_t *data, size_t len) {
    if (!open_udp()) return false;
    sockaddr_in to = addr(ip, port);
    return sendto(udp_fd, data, len, 0, (sockaddr *)&to, sizeof to) == (int)len;
}

static bool io_tcp_connect(void *, uint32_t ip, uint16_t port) {
    close_tcp();
    int fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd < 0) return false;
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK);
    int yes = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof yes);
    sockaddr_in to = addr(ip, port);
    if (connect(fd, (sockaddr *)&to, sizeof to) < 0 && errno != EINPROGRESS) {
        close(fd);
        return false;
    }
    tcp_fd = fd;
    tcp_dialling = true;  // net_poll reports the outcome
    return true;
}

static int io_tcp_write(void *, const uint8_t *data, size_t len) {
    if (tcp_fd < 0) return -1;
    int n = send(tcp_fd, data, len, MSG_DONTWAIT);
    if (n >= 0) return n;
    return errno == EAGAIN || errno == EWOULDBLOCK ? 0 : -1;
}

static void io_tcp_close(void *) { close_tcp(); }

static void io_random(void *, uint8_t *out, size_t len) {
    // Hardware RNG; with the radio on it is a true random source.
    esp_fill_random(out, len);
}

static void io_deliver(void *, const uint8_t *data, size_t len) {
    if (deliver_fn) deliver_fn(data, len);
}

static void io_changed(void *) { changed = true; }

static const gn_net_io_t io = {nullptr,        io_radio_join, io_radio_off, io_udp_send, io_tcp_connect,
                               io_tcp_write,   io_tcp_close,  io_random,    io_deliver,  io_changed};

// ---- public ---------------------------------------------------------------------

void net_begin(void (*deliver)(const uint8_t *, size_t)) {
    deliver_fn = deliver;
    uint8_t uid[GN_UID_SIZE];
    esp_efuse_mac_get_default(uid);
    gn_config_t cfg;
    bool stored = load(&cfg);
    gn_net_begin(&machine, &io, uid, stored ? &cfg : nullptr, millis());
    gn_wipe(&cfg, sizeof cfg);
}

static void poll_radio(uint32_t now) {
    if (!radio_on) return;
    bool up = WiFi.status() == WL_CONNECTED;
    uint32_t ip = 0;
    if (up) {
        IPAddress a = WiFi.localIP();
        ip = ((uint32_t)a[0] << 24) | ((uint32_t)a[1] << 16) | ((uint32_t)a[2] << 8) | a[3];
        if (ip == 0) up = false;  // associated, no DHCP lease yet
    }
    if (ip != udp_ip) {
        close_udp();  // made for the old address
        udp_ip = ip;
    }
    gn_net_radio(&machine, up, ip, now);
}

static void poll_udp(uint32_t now) {
    if (udp_fd < 0) return;
    for (int i = 0; i < 8; i++) {
        uint8_t buf[64];
        sockaddr_in from = {};
        socklen_t flen = sizeof from;
        int n = recvfrom(udp_fd, buf, sizeof buf, MSG_DONTWAIT, (sockaddr *)&from, &flen);
        if (n < 0) break;
        gn_net_udp(&machine, ntohl(from.sin_addr.s_addr), ntohs(from.sin_port), buf, (size_t)n, now);
    }
}

static void poll_tcp(uint32_t now) {
    if (tcp_fd < 0) return;
    if (tcp_dialling) {
        fd_set w;
        FD_ZERO(&w);
        FD_SET(tcp_fd, &w);
        timeval zero = {0, 0};
        if (select(tcp_fd + 1, nullptr, &w, nullptr, &zero) <= 0) return;
        int err = 0;
        socklen_t elen = sizeof err;
        getsockopt(tcp_fd, SOL_SOCKET, SO_ERROR, &err, &elen);
        tcp_dialling = false;
        if (err) {
            close_tcp();
            gn_net_tcp_closed(&machine, now);
        } else {
            gn_net_tcp_connected(&machine, now);
        }
        return;
    }
    // Bounded like the serial side, so touches still get their turn.
    size_t budget = 16384;
    while (tcp_fd >= 0 && budget > 0) {
        uint8_t buf[1024];
        int n = recv(tcp_fd, buf, sizeof buf, MSG_DONTWAIT);
        if (n > 0) {
            budget = (size_t)n > budget ? 0 : budget - (size_t)n;
            gn_net_tcp_data(&machine, buf, (size_t)n, millis());
        } else if (n == 0 || (errno != EAGAIN && errno != EWOULDBLOCK)) {
            close_tcp();
            gn_net_tcp_closed(&machine, now);
            return;
        } else {
            return;
        }
    }
}

void net_poll() {
    uint32_t now = millis();
    poll_radio(now);
    poll_udp(now);
    poll_tcp(now);
    gn_net_tick(&machine, millis());
    if (machine.last_dirty) {
        machine.last_dirty = false;
        save_last_host(machine.cfg.last_ip, machine.cfg.last_port);
    }
}

void net_set_usb_active(bool active) { gn_net_set_usb_active(&machine, active, millis()); }

bool net_send(const uint8_t *data, size_t len) { return gn_net_send(&machine, data, len); }

bool net_online() { return gn_net_online(&machine); }

bool net_configured() { return machine.configured; }

bool net_join(const uint8_t *payload, size_t len) {
    gn_config_t cfg;
    if (!gn_parse_join(payload, len, &cfg)) return false;
    save(&cfg);
    gn_net_configure(&machine, &cfg, millis());
    gn_wipe(&cfg, sizeof cfg);
    return true;
}

void net_forget() {
    erase();
    gn_net_configure(&machine, nullptr, millis());
}

size_t net_status(uint8_t *out) { return gn_net_write_status(&machine, net_rssi(), out); }

bool net_take_changed() {
    bool c = changed;
    changed = false;
    return c;
}

const gn_net_t &net_machine() { return machine; }

int8_t net_rssi() { return radio_on && machine.radio_up ? (int8_t)WiFi.RSSI() : 0; }
