// Wi-Fi: the ESP32 side of the wireless link (docs/wireless.md). All the
// logic (joining, discovery, the handshake, records, retries) is the
// portable state machine in lib/glance_net (gn_net), which also runs on a
// desktop in firmware/host/netboard.c. This file only connects it to the
// radio, lwIP sockets, the random source and NVS.
//
// A board that was never set up never touches the radio: WiFi.mode() is
// first called when NET_JOIN arrives or a stored network is loaded.
#pragma once

#include <stddef.h>
#include <stdint.h>

#include "gn_net.h"

// Loads the stored network (if any) and starts the state machine.
// `deliver` gets Glance protocol bytes from the host.
void net_begin(void (*deliver)(const uint8_t *data, size_t len));
// Every loop: radio state, sockets, timers.
void net_poll();

// A host is talking over USB (the wireless link closes and waits).
void net_set_usb_active(bool active);

// Protocol bytes to the host over Wi-Fi. False when not online.
bool net_send(const uint8_t *data, size_t len);
bool net_online();
bool net_configured();

// NET_JOIN's payload: store it and start joining. False when malformed.
bool net_join(const uint8_t *payload, size_t len);
// Forget the network and the key; the radio goes off.
void net_forget();

// NET_STATUS's payload (at most GN_STATUS_MAX bytes).
size_t net_status(uint8_t *out);
// True once after each change worth reporting.
bool net_take_changed();

// For the idle screen.
const gn_net_t &net_machine();
int8_t net_rssi();
