// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
package yamabiko

import (
	"bytes"
	"context"

	"io"
	"net"

	"github.com/AFK-in-RL/tsubasa/crypto"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/sizing"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type stalledDesktopAdapter struct {
	entered  chan struct{}
	gate     chan struct{}
	once     sync.Once
	received chan []byte
}

func (s *stalledDesktopAdapter) ReadPacket() ([]byte, error) { return nil, io.EOF }
func (s *stalledDesktopAdapter) Close() error                { return nil }
func (s *stalledDesktopAdapter) RingFullDrops() uint64       { return 7 }
func (s *stalledDesktopAdapter) release()                    { s.once.Do(func() { close(s.gate) }) }
func (s *stalledDesktopAdapter) WritePacket(p []byte) error {
	select {
	case s.entered <- struct{}{}:
	default:
	}
	<-s.gate
	if len(p) == 1 && p[0] == 0 {
		return io.ErrShortWrite
	}
	s.received <- bytes.Clone(p)
	return nil
}
func stallFixture() *stalledDesktopAdapter {
	return &stalledDesktopAdapter{entered: make(chan struct{}, 1), gate: make(chan struct{}), received: make(chan []byte, 32)}
}
func (a *stalledDesktopAdapter) expect(t *testing.T, want byte) {
	t.Helper()
	select {
	case p := <-a.received:
		if !bytes.Equal(p, []byte{want}) {
			t.Fatalf("got %v want %d", p, want)
		}
	case <-time.After(2 * time.Second):
		t.Fatalf("missing %d", want)
	}
}

// Count writes accepted by the application side of a real UDP decoder.
type countedPort struct {
	*tunPort
	calls atomic.Int32
}

func (p *countedPort) WritePacket(b []byte) error { p.calls.Add(1); return p.tunPort.WritePacket(b) }
func TestDesktopDeliveryUDPStall(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	listen := func() *net.UDPConn {
		u, e := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(func() { u.Close() })
		return u
	}
	echo, srv := listen(), listen()
	go func() {
		b := make([]byte, 4096)
		for {
			n, peer, e := echo.ReadFromUDP(b)
			if e != nil {
				return
			}
			_, _ = echo.WriteToUDP(b[:n], peer)
		}
	}()
	cfg := relay.Config{PSK: crypto.DerivePSK("desktop stalled adapter local fixture only"), MaxWire: 1452, Policy: sizing.Auto, Idle: 30 * time.Second, Look: "quic", LookName: "www.cloudflare.com"}
	go relay.NewServer(srv, echo.LocalAddr().(*net.UDPAddr), cfg).Run(ctx)
	a := stallFixture()
	defer a.release()
	m := newTunMux(desktopInbound(ctx, a))
	p := &countedPort{tunPort: m.Port()}
	m.Activate(p.tunPort)
	c := relay.NewPacketClient(p, []*net.UDPAddr{srv.LocalAddr().(*net.UDPAddr)}, cfg, 0)
	if e := c.Start(ctx); e != nil {
		t.Fatal(e)
	}
	for i := 1; i <= 12; i++ {
		b := []byte{byte(i)}
		p.in <- &b
		if i == 1 {
			select {
			case <-a.entered:
			case <-time.After(2 * time.Second):
				t.Fatal("first reply missing")
			}
		}
		time.Sleep(4 * time.Millisecond)
	}
	for end := time.Now().Add(500 * time.Millisecond); p.calls.Load() < 12 && time.Now().Before(end); {
		time.Sleep(time.Millisecond)
	}
	if n := p.calls.Load(); n != 12 {
		t.Fatalf("decoder stalled: %d/12 replies reached the port before adapter release", n)
	}
	a.release()
	for i := 1; i <= 12; i++ {
		a.expect(t, byte(i))
	}
	t.Log("12/12 delivered in order after adapter release")
}
