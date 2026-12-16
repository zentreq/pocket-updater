// SPDX-License-Identifier: GPL-3.0-only
// Use the pinned, bundled libusb dylib (same dependency as the existing backup path).
#include "WL83USB.h"
#include <libusb.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <string.h>
#include <pthread.h>

#define API(X) \
 X(libusb_init) X(libusb_exit) X(libusb_get_device_list) X(libusb_free_device_list) \
 X(libusb_get_device_descriptor) X(libusb_get_active_config_descriptor) X(libusb_free_config_descriptor) \
 X(libusb_open) X(libusb_close) X(libusb_claim_interface) X(libusb_release_interface) \
 X(libusb_detach_kernel_driver) X(libusb_attach_kernel_driver) X(libusb_bulk_transfer) \
 X(libusb_error_name) X(libusb_get_configuration) X(libusb_set_option) X(libusb_set_log_cb)

// The helper has one WL83 connection per process. Retain only the most recent
// Darwin capture/claim diagnostic; do not dump USB traffic or unrelated devices.
static pthread_mutex_t diagnostic_lock = PTHREAD_MUTEX_INITIALIZER;
static char claim_detail[384];
static void capture_log(libusb_context *ctx, enum libusb_log_level level, const char *line) {
    (void)ctx;
    if (level > LIBUSB_LOG_LEVEL_WARNING || !line) return;
    if (!strstr(line,"darwin_claim_interface") && !strstr(line,"darwin_reenumerate_device") &&
        !strstr(line,"darwin_get_interface") && !strstr(line,"darwin_set_configuration") &&
        !strstr(line,"darwin_detach_kernel_driver") && !strstr(line,"darwin_restore_state")) return;
    pthread_mutex_lock(&diagnostic_lock);
    snprintf(claim_detail,sizeof(claim_detail),"%s",line);
    claim_detail[strcspn(claim_detail,"\r\n")]=0;
    pthread_mutex_unlock(&diagnostic_lock);
}

struct wl83_usb {
    void *lib;
    libusb_context *ctx;
    libusb_device_handle *dev;
    int interface, claimed, detached;
    unsigned char in_ep, out_ep;
#define FIELD(name) __typeof__(&name) name;
    API(FIELD)
#undef FIELD
};

static void close_impl(void *opaque, int reattach) {
    struct wl83_usb *u = opaque;
    if (!u) return;
    if (u->dev) {
        if (u->claimed) u->libusb_release_interface(u->dev,u->interface);
        if (u->detached && reattach) u->libusb_attach_kernel_driver(u->dev,u->interface);
        u->libusb_close(u->dev);
    }
    if (u->ctx) u->libusb_exit(u->ctx);
    if (u->lib) dlclose(u->lib);
    free(u);
}

void wl83_usb_close(void *opaque) { close_impl(opaque,1); }
void wl83_usb_close_no_reattach(void *opaque) { close_impl(opaque,0); }

void *wl83_usb_open(const char *library, char *error, size_t error_size) {
    struct wl83_usb *u = calloc(1,sizeof(*u));
    libusb_device **list = NULL, *target = NULL;
    struct libusb_config_descriptor *cfg = NULL;
    int rc = 0, count = 0, candidates = 0;
    int first_claim = 0, detach_result = 0, config_before = -1, config_after = -1;
    int first_attempted = 0, detach_attempted = 0;
    const char *stage = "allocate WL83 transport";
    if (!u) { snprintf(error,error_size,"%s",stage); return NULL; }
    if (geteuid()!=0) { stage="administrator authorization required"; goto fail; }
    stage="load bundled libusb";
    u->lib = dlopen(library,RTLD_NOW|RTLD_LOCAL);
    if (!u->lib) goto fail;
#define LOAD(name) do { *(void **)(&u->name) = dlsym(u->lib,#name); if (!u->name) goto fail; } while (0);
    API(LOAD)
#undef LOAD
    stage="initialize libusb";
    if ((rc=u->libusb_init(&u->ctx))!=0) goto fail;
    pthread_mutex_lock(&diagnostic_lock);
    claim_detail[0]=0;
    pthread_mutex_unlock(&diagnostic_lock);
    u->libusb_set_log_cb(u->ctx,capture_log,LIBUSB_LOG_CB_CONTEXT);
    (void)u->libusb_set_option(u->ctx,LIBUSB_OPTION_LOG_LEVEL,LIBUSB_LOG_LEVEL_WARNING);
    stage="enumerate USB 4c4a:2942";
    // The operator enters ROM manually. Give macOS time to enumerate.
    for (int attempt=0;attempt<150;attempt++) {
        ssize_t n=u->libusb_get_device_list(u->ctx,&list);
        if (n<0) { rc=(int)n; goto fail; }
        count=0;target=NULL;
        for (ssize_t i=0;i<n;i++) {
            struct libusb_device_descriptor d;
            if (u->libusb_get_device_descriptor(list[i],&d)==0 && d.idVendor==0x4c4a && d.idProduct==0x2942) {count++;target=list[i];}
        }
        if (count) break;
        u->libusb_free_device_list(list,1);list=NULL;
        usleep(200000);
    }
    if (count!=1) {stage=count?"More than one WL83 ROM device present":"No WL83 ROM device (4c4a:2942) found";goto fail;}
    stage="inspect WL83 active USB configuration";
    if ((rc=u->libusb_get_active_config_descriptor(target,&cfg))!=0) goto fail;
    for (int i=0;i<cfg->bNumInterfaces;i++) {
        const struct libusb_interface *it=&cfg->interface[i];
        for (int j=0;j<it->num_altsetting;j++) {
            const struct libusb_interface_descriptor *a=&it->altsetting[j];
            if (a->bInterfaceClass!=8 || a->bInterfaceSubClass!=6 || a->bInterfaceProtocol!=0x50 || a->bAlternateSetting!=0) continue;
            unsigned char in=0,out=0;int ni=0,no=0;
            for (int k=0;k<a->bNumEndpoints;k++) {
                const struct libusb_endpoint_descriptor *e=&a->endpoint[k];
                if ((e->bmAttributes&3)!=2) continue;
                if (e->bEndpointAddress&0x80) {in=e->bEndpointAddress;ni++;}
                else {out=e->bEndpointAddress;no++;}
            }
            if (ni==1 && no==1) {candidates++;u->in_ep=in;u->out_ep=out;u->interface=a->bInterfaceNumber;}
        }
    }
    if (candidates!=1) {stage="WL83 requires exactly one SCSI bulk-only interface";goto fail;}
    u->libusb_free_config_descriptor(cfg);cfg=NULL;
    stage="open WL83 USB device";
    if ((rc=u->libusb_open(target,&u->dev))!=0) goto fail;
    u->libusb_free_device_list(list,1);list=NULL;
    stage="claim WL83 interface";
    (void)u->libusb_get_configuration(u->dev,&config_before);
    first_attempted=1;
    rc=first_claim=u->libusb_claim_interface(u->dev,u->interface);
    if (rc!=0) {
        stage="capture WL83 interface from macOS disk driver";
        detach_attempted=1;
        if ((rc=detach_result=u->libusb_detach_kernel_driver(u->dev,u->interface))!=0) goto fail;
        u->detached=1;
        stage="claim captured WL83 interface";
        for (int i=0;i<30;i++) {
            usleep(100000);rc=u->libusb_claim_interface(u->dev,u->interface);
            if (rc==0) break;
        }
        (void)u->libusb_get_configuration(u->dev,&config_after);
        if (rc!=0) goto fail;
    }
    u->claimed=1;
    return u;
fail:
    pthread_mutex_lock(&diagnostic_lock);
    if (first_attempted) {
        snprintf(error,error_size,"%s (libusb %d/%s; euid=%u; interface=%d; first claim=%d; detach=%s%d; configuration=%d/%d)%s%s",
            stage,rc,u->libusb_error_name(rc),(unsigned)geteuid(),u->interface,first_claim,
            detach_attempted?"":"not attempted: ",detach_result,config_before,config_after,
            claim_detail[0]?"; ":"",claim_detail);
    } else {
        snprintf(error,error_size,"%s (libusb %d)",stage,rc);
    }
    pthread_mutex_unlock(&diagnostic_lock);
    if (cfg) u->libusb_free_config_descriptor(cfg);
    if (list) u->libusb_free_device_list(list,1);
    wl83_usb_close(u);
    return NULL;
}

static int transfer(struct wl83_usb *u, unsigned char ep, unsigned char *p, int size, int timeout_ms) {
    if (!u || !u->claimed || size<1 || size>4096 || timeout_ms<1 || timeout_ms>15000) return -1001;
    int actual=0;
    int rc=u->libusb_bulk_transfer(u->dev,ep,p,size,&actual,(unsigned int)timeout_ms);
    return rc!=0 ? rc : (actual==size ? 0 : -1002);
}
int wl83_usb_send(void *handle, const uint8_t *bytes, int size, int timeout_ms) {
    struct wl83_usb *u=handle;
    return u ? transfer(u,u->out_ep,(unsigned char *)bytes,size,timeout_ms) : -1001;
}
int wl83_usb_receive(void *handle, uint8_t *bytes, int size, int timeout_ms) {
    struct wl83_usb *u=handle;
    return u ? transfer(u,u->in_ep,bytes,size,timeout_ms) : -1001;
}

