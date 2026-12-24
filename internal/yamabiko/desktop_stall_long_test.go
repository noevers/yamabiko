// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
package yamabiko

import (
	"bytes"
	"context"
	"log"
	"net"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/AFK-in-RL/tsubasa/crypto"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/sizing"
)

type sessionLog struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (s *sessionLog) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.Write(p)
}
func (s *sessionLog) snapshot() string { s.mu.Lock(); defer s.mu.Unlock(); return s.b.String() }
func TestDesktopDeliveryLongStall(t *testing.T) {
	if testing.Short() {
		t.Skip("35-second stall")
	}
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
	var events sessionLog
	cfg := relay.Config{PSK: crypto.DerivePSK("desktop backpressure liveness local test only"), MaxWire: 1452, Policy: sizing.Auto, Idle: 60 * time.Second, Look: "quic", LookName: "www.cloudflare.com", Measure: true, Calibrate: true, FEC: relay.FECConfig{Enabled: true, MaxGen: 8, MinRedundancy: 1, FlushInterval: 20 * time.Millisecond, AdaptInterval: time.Second}}
	go relay.NewServer(srv, echo.LocalAddr().(*net.UDPAddr), cfg).Run(ctx)
	cfg.Logger = log.New(&events, "", 0)
	a := stallFixture()
	a.received = make(chan []byte, 256)
	defer a.release()
	m := newTunMux(desktopInbound(ctx, a))
	p := &countedPort{tunPort: m.Port()}
	m.Activate(p.tunPort)
	c := relay.NewPacketClient(p, []*net.UDPAddr{srv.LocalAddr().(*net.UDPAddr)}, cfg, time.Second)
	if e := c.Start(ctx); e != nil {
		t.Fatal(e)
	}
	send := func(i int) { b := []byte{byte(i)}; p.in <- &b }
	send(1)
	select {
	case <-a.entered:
	case <-time.After(2 * time.Second):
		t.Fatal("first reply missing")
	}
	tick := time.NewTicker(250 * time.Millisecond)
	defer tick.Stop()
	for i := 2; i <= 141; i++ {
		<-tick.C
		send(i)
	}
	for end := time.Now().Add(2 * time.Second); p.calls.Load() < 141 && time.Now().Before(end); {
		time.Sleep(time.Millisecond)
	}
	if n := p.calls.Load(); n != 141 {
		t.Fatalf("before release: %d/141\n%s", n, events.snapshot())
	}
	a.release()
	for i := 1; i <= 141; i++ {
		a.expect(t, byte(i))
	}
	send(142)
	a.expect(t, 142)
	s := events.snapshot()
	t.Logf("35s stall: 141 queued, 142 ordered replies including post-release, tunnel up=%d, silent=%d, diagnostics=%v", strings.Count(s, "tunnel up"), strings.Count(s, "silent:"), m.DiagnosticStats())
	if strings.Count(s, "tunnel up") != 1 || strings.Contains(s, "silent:") || strings.Contains(s, "reconnecting") {
		t.Fatal(s)
	}
}
