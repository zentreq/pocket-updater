// SPDX-License-Identifier: GPL-3.0-only
// Dedicated libusb capture for Tank Pro ROM 4c4a:2942. No general USB API in the app.
#ifndef POCKET_WL83_USB_H
#define POCKET_WL83_USB_H
#include <stdint.h>
#include <stddef.h>
void *wl83_usb_open(const char *library, char *error, size_t error_size);
int wl83_usb_send(void *handle, const uint8_t *bytes, int size, int timeout_ms);
int wl83_usb_receive(void *handle, uint8_t *bytes, int size, int timeout_ms);
void wl83_usb_close(void *handle);
void wl83_usb_close_no_reattach(void *handle);
#endif

