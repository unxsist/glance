// The link to the host: USB serial, and Wi-Fi once set up (net.h). Framing,
// packet handling, replies to whichever host is talking.
#pragma once

#include <stddef.h>
#include <stdint.h>

#define LINK_BAUD 921600
// Fastest rate a host may switch to with SPEED (docs/protocol.md, section 9).
// The CH340 on the usual boards does 2 Mbaud; the host picks the rate.
#define LINK_MAX_BAUD 2000000

// Opens the port. Text printed with link_log before link_begin goes out as
// plain text (the boot log); after it, as LOG packets.
void link_open();
// Ends the plain-text boot log and announces the board with INFO.
void link_begin();
// Starts Wi-Fi when a network is stored (net.h). After link_begin.
void link_net_begin();
// Forget the network and pairing key (the board's own button), as NET_FORGET.
void link_net_forget();
// Reads and handles whatever arrived. Call every loop.
void link_poll();
// Bytes have arrived on serial lately (1.5 s) and none of them made a valid
// packet in that time: a program other than Glance is talking to the port.
bool link_foreign_bytes();

void link_send(uint8_t type, const uint8_t *payload, size_t len);
void link_send_info(uint8_t extra_flags);
void link_log(uint8_t level, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
bool link_started();
