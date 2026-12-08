/*
 * libFuzzer target for the board's wireless state machine (lib/glance_net):
 * the input is a script of platform events (UDP datagrams, TCP bytes, dials,
 * closes, timer ticks, USB activity, NET_JOIN payloads), with a real host
 * role on the other end of the TCP link so that scripts can complete the
 * handshake and send sealed records too. Built and run by
 * scripts/test-wireless.sh when clang has -fsanitize=fuzzer.
 *
 * Each step: op:u8 len:u16 LE, then len bytes.
 */
#include <stdlib.h>
#include <string.h>
#include "gn_net.h"
#include "gn_crypto.h"
static const uint8_t KEY[32] = {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32};
static const uint8_t UID[6] = {2,0x77,0,0,0,1};
static uint8_t wire[8192]; static size_t wire_len;
static void r_join(void*c,const char*s,const char*p){(void)c;(void)s;(void)p;}
static void r_off(void*c){(void)c;}
static bool u_send(void*c,uint32_t ip,uint16_t port,const uint8_t*d,size_t l){(void)c;(void)ip;(void)port;(void)d;(void)l;return true;}
static bool t_conn(void*c,uint32_t ip,uint16_t port){(void)c;(void)ip;(void)port;return true;}
static int t_write(void*c,const uint8_t*d,size_t l){(void)c; if(wire_len+l<=sizeof wire){memcpy(wire+wire_len,d,l);wire_len+=l;} return (int)l;}
static void t_close(void*c){(void)c;}
static uint32_t rs=1; static void rnd(void*c,uint8_t*o,size_t l){(void)c;for(size_t i=0;i<l;i++){rs=rs*1103515245+12345;o[i]=(uint8_t)(rs>>16);}}
size_t fuzz_delivered; /* read by nothing; keeps the plaintext path alive */
static void deliv(void*c,const uint8_t*d,size_t l){(void)c;(void)d;fuzz_delivered+=l;}
static void chg(void*c){(void)c;}
static bool lookup(void*c,const uint8_t u[6],uint8_t k[32]){(void)c;(void)u;memcpy(k,KEY,32);return true;}
static uint8_t hostout[8192]; static size_t hostout_len;
static void hwrite(void*c,const uint8_t*d,size_t l){(void)c;if(hostout_len+l<=sizeof hostout){memcpy(hostout+hostout_len,d,l);hostout_len+=l;}}
int LLVMFuzzerTestOneInput(const uint8_t *data, size_t len) {
    static gn_net_t n; memset(&n,0,sizeof n);
    gn_net_io_t io={0,r_join,r_off,u_send,t_conn,t_write,t_close,rnd,deliv,chg};
    gn_config_t cfg; memset(&cfg,0,sizeof cfg); strcpy(cfg.ssid,"x"); memcpy(cfg.key,KEY,32); cfg.port=47478;
    uint32_t now=1; rs=1; wire_len=0;
    gn_net_begin(&n,&io,UID,&cfg,now);
    gn_net_radio(&n,true,0x7f000002,now);
    gn_net_tick(&n,now+=10);
    gn_conn_t host; gn_conn_io_t hio={0,hwrite,0,lookup};
    size_t i=0;
    while (i+3<=len) {
        uint8_t op=data[i]; size_t l=data[i+1]|(data[i+2]<<8); i+=3; if(l>len-i) l=len-i;
        const uint8_t *p=data+i; i+=l;
        switch(op%8){
        case 0: gn_net_udp(&n,0x7f000001,47478,p,l,now); break;
        case 1: gn_net_tcp_connected(&n,now); if(op&8){ // run a real handshake
                    uint8_t nh[16]={0}; gn_conn_host_start(&host,nh); hostout_len=0;
                    gn_conn_push(&host,wire,wire_len,&hio); wire_len=0;
                    gn_net_tcp_data(&n,hostout,hostout_len,now); hostout_len=0;
                    gn_conn_push(&host,wire,wire_len,&hio); wire_len=0; } break;
        case 2: gn_net_tcp_data(&n,p,l,now); break;
        case 3: if(host.state==GN_CONN_OPEN){hostout_len=0; gn_conn_send(&host,p,l,&hio); gn_net_tcp_data(&n,hostout,hostout_len,now);} break;
        case 4: gn_net_tcp_closed(&n,now); break;
        case 5: now += l*37; gn_net_tick(&n,now); break;
        case 6: gn_net_set_usb_active(&n,l&1,now); break;
        case 7: { gn_config_t c2; if (gn_parse_join(p,l,&c2)) gn_net_configure(&n,&c2,now); uint8_t st[GN_STATUS_MAX]; gn_net_write_status(&n,-50,st);} break;
        }
        if (wire_len > 4096) wire_len = 0;
    }
    return 0;
}
