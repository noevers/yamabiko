// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
package yamabiko

import (
	"context"
	"log"
	"sync"
	"sync/atomic"

	"github.com/AFK-in-RL/tsubasa/relay"
)

// One bounded writer per adapter keeps slow inbound routing and device writes
// off the UDP decoder. The caller owns the adapter and closes it at shutdown.
type desktopDelivery struct {
	relay.PacketIO
	ctx                context.Context
	pending            chan *[]byte
	pool               sync.Pool
	drops, writeErrors atomic.Uint64
	stopped            chan struct{}
}

func desktopInbound(ctx context.Context, app relay.PacketIO) relay.PacketIO {
	return newDesktopDelivery(ctx, app, muxQueue)
}
func newDesktopDelivery(ctx context.Context, app relay.PacketIO, depth int) *desktopDelivery {
	d := &desktopDelivery{PacketIO: app, ctx: ctx, pending: make(chan *[]byte, depth), stopped: make(chan struct{})}
	d.pool.New = func() any { p := make([]byte, 0, muxBufSize); return &p }
	go d.runWriter()
	return d
}
func (d *desktopDelivery) release(p *[]byte) {
	if cap(*p) == muxBufSize {
		d.pool.Put(p)
	}
}
func (d *desktopDelivery) WritePacket(pkt []byte) error {
	if err := d.ctx.Err(); err != nil {
		return err
	}
	// Decode may reuse the input as soon as this method returns.
	p := d.pool.Get().(*[]byte)
	*p = append((*p)[:0], pkt...)
	select {
	case d.pending <- p:
	default:
		d.drops.Add(1)
		d.release(p)
	}
	return nil
}
func (d *desktopDelivery) runWriter() {
	defer close(d.stopped)
	for {
		select {
		case <-d.ctx.Done():
			return
		case p := <-d.pending:
			if d.ctx.Err() != nil {
				return
			}
			err := d.PacketIO.WritePacket(*p)
			d.release(p)
			if err != nil && d.ctx.Err() == nil {
				if n := d.writeErrors.Add(1); n&(n-1) == 0 {
					log.Printf("yamabiko: TUN downstream write failed (%d): %v", n, err)
				}
			}
		}
	}
}
func (d *desktopDelivery) RingFullDrops() uint64 {
	if r, ok := d.PacketIO.(interface{ RingFullDrops() uint64 }); ok {
		return r.RingFullDrops()
	}
	return 0
}
