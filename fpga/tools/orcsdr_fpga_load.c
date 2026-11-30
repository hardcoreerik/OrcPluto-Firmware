/* orcsdr_fpga_load - load a bitstream into the Zynq PL from userspace, no kernel module.
 *
 * Why this exists: on this kernel /sys/class/fpga_manager/fpga0 has no `firmware`
 * attribute, CONFIG_FPGA_BRIDGE is not set, CONFIG_OF_OVERLAY is not set and there is no
 * /sys/kernel/config/device-tree/overlays. So the sysfs and configfs routes are all
 * absent. CONFIG_FPGA_MGR_ZYNQ_FPGA=y though, which means the hardware is there and only
 * the plumbing is missing.
 *
 * This drives the Zynq PCAP interface directly:
 *   SLCR   0xF8000000  - FPGA reset / clock control
 *   DEVCFG 0xF8007000  - PCAP control, status, DMA
 *
 * DANGER, READ BEFORE RUNNING:
 *   - The zynq-fpga driver is bound and owns these registers. Writing them behind its back
 *     can wedge the AXI path. The only recovery is a power cycle.
 *   - Loading wipes all PL state, including the AD9361 interface logic, so iiod must be
 *     stopped first and started again after a successful load.
 *   - The input must be the byte-swapped .bin (starts 66 55 99 AA), NOT a .bit. Use
 *     bit_to_bin.py to produce it.
 *   - Defaults to dry run. Pass --commit to actually write.
 *
 * Build (on the Pluto, or cross):
 *   gcc -O2 -o orcsdr_fpga_load orcsdr_fpga_load.c
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>

#define SLCR_BASE   0xF8000000u
#define DEVCFG_BASE 0xF8007000u
#define MAP_SIZE    0x1000u

/* SLCR */
#define SLCR_LOCK       0x004
#define SLCR_UNLOCK     0x008
#define SLCR_FPGA_RST   0x240
#define UNLOCK_KEY      0xDF0D
#define LOCK_KEY        0x767B

/* DEVCFG */
#define CTRL            0x000
#define STATUS          0x004
#define INT_STS         0x00C
#define INT_MASK        0x010
#define STATUS_CLR      0x014
#define DMA_SRC         0x018
#define DMA_DST         0x01C
#define DMA_SRC_LEN     0x020
#define DMA_DST_LEN     0x024
#define UNLOCK          0x034
#define UNLOCK_KEY_DC   0x757BDF0D

#define CTRL_PCAP_PR     (1u << 0)
#define CTRL_PCAP_EN     (1u << 1)
#define CTRL_PCAP_MODE   (1u << 2)
#define CTRL_RESET       (1u << 4)
#define INT_DMA_DONE     (1u << 13)
#define STATUS_DMA_BUSY  (1u << 12)
#define STATUS_PCFG_INIT (1u << 4)

static volatile uint32_t *slcr, *devcfg;

static void wr(volatile uint32_t *b, uint32_t off, uint32_t v) { *(volatile uint32_t *)((char *)b + off) = v; }
static uint32_t rd(volatile uint32_t *b, uint32_t off) { return *(volatile uint32_t *)((char *)b + off); }

static void *mapit(uint32_t base)
{
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) { perror("/dev/mem"); exit(1); }
    void *p = mmap(0, MAP_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, base);
    close(fd);
    if (p == MAP_FAILED) { perror("mmap"); exit(1); }
    return p;
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "usage: %s <bitstream.bin> [--commit]\n", argv[0]);
        return 2;
    }
    int commit = (argc > 2 && strcmp(argv[2], "--commit") == 0);

    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror(argv[1]); return 1; }
    fseek(f, 0, SEEK_END);
    long len = ftell(f);
    fseek(f, 0, SEEK_SET);

    unsigned char *buf = malloc(len);
    if (fread(buf, 1, len, f) != (size_t)len) { perror("read"); return 1; }
    fclose(f);

    if (len < 4 || buf[0] != 0x66 || buf[1] != 0x55 || buf[2] != 0x99 || buf[3] != 0xAA) {
        fprintf(stderr, "refusing: not a byte-swapped .bin (need 66 55 99 aa, got %02x %02x %02x %02x)\n",
                buf[0], buf[1], buf[2], buf[3]);
        fprintf(stderr, "convert a .bit with bit_to_bin.py first\n");
        return 1;
    }
    /* PCAP DMA works in whole 4-byte words. */
    long words = len / 4;

    printf("bitstream   %s\n", argv[1]);
    printf("bytes       %ld  (%ld words)\n", len, words);
    printf("mode        %s\n", commit ? "COMMIT - will write to the PL" : "dry run");

    slcr   = mapit(SLCR_BASE);
    devcfg = mapit(DEVCFG_BASE);

    printf("devcfg status 0x%08x  pcfg_init=%d\n",
           rd(devcfg, STATUS), (rd(devcfg, STATUS) & STATUS_PCFG_INIT) ? 1 : 0);

    if (!commit) {
        printf("dry run: not writing. re-run with --commit to load.\n");
        return 0;
    }

    /* Unlock SLCR, assert FPGA reset, release it. */
    wr(slcr, SLCR_UNLOCK, UNLOCK_KEY);
    wr(slcr, SLCR_FPGA_RST, 0x1);
    usleep(1000);
    wr(slcr, SLCR_FPGA_RST, 0x0);
    wr(slcr, SLCR_LOCK, LOCK_KEY);

    /* Unlock devcfg, clear stale interrupts. */
    wr(devcfg, UNLOCK, UNLOCK_KEY_DC);
    wr(devcfg, INT_STS, 0xFFFFFFFF);
    wr(devcfg, STATUS_CLR, 0xFFFFFFFF);

    /* PCAP mode: enable, no reset, plain PCAP. */
    wr(devcfg, CTRL, CTRL_PCAP_EN | CTRL_PCAP_MODE);
    usleep(1000);

    wr(devcfg, DMA_SRC, (uint32_t)(uintptr_t)buf);
    wr(devcfg, DMA_DST, DEVCFG_BASE + DMA_SRC);   /* destination is the PCAP port */
    wr(devcfg, DMA_SRC_LEN, (uint32_t)(words * 4));
    wr(devcfg, INT_MASK, ~INT_DMA_DONE);

    printf("waiting for DMA...\n");
    for (int i = 0; i < 2000; i++) {
        uint32_t st = rd(devcfg, INT_STS);
        if (st & INT_DMA_DONE) {
            wr(devcfg, INT_STS, INT_DMA_DONE);
            printf("DMA complete after %d ms\n", i);
            uint32_t s = rd(devcfg, STATUS);
            printf("devcfg status 0x%08x  pcfg_init=%d dma_busy=%d\n", s,
                   (s & STATUS_PCFG_INIT) ? 1 : 0, (s & STATUS_DMA_BUSY) ? 1 : 0);
            printf("done. If the radio stopped responding, power cycle.\n");
            return 0;
        }
        usleep(1000);
    }
    fprintf(stderr, "timeout waiting for DMA_DONE; device may be wedged - power cycle\n");
    return 1;
}
