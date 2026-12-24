// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
package yamabiko

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"
	"time"
)

func TestDesktopDeliveryBackpressure(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	a := stallFixture()
	defer a.release()
	d := newDesktopDelivery(ctx, a, 2)
	m := newTunMux(d)
	port := m.Port()
	if err := port.WritePacket([]byte{1}); err != nil {
		t.Fatal(err)
	}
	select {
	case <-a.entered:
	case <-time.After(time.Second):
		t.Fatal("writer not started")
	}
	buf := []byte{2}
	for i := byte(2); i <= 4; i++ {
		buf[0] = i
		if err := port.WritePacket(buf); err != nil {
			t.Fatal(err)
		}
	}
	buf[0] = 99
	addr := freeTCPAddr(t)
	stop, _, err := runControl(addr, &fakeControlTransport{}, []string{"a"}, "", nil, nil, nil, nil, m)
	if err != nil {
		t.Fatal(err)
	}
	defer stop()
	check := func(wantErr uint64) {
		t.Helper()
		res, err := (&http.Client{Timeout: time.Second}).Get("http://" + addr + "/status")
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		var v struct {
			D map[string]uint64 `json:"tun_diagnostics"`
		}
		if err := json.NewDecoder(res.Body).Decode(&v); err != nil {
			t.Fatal(err)
		}
		for key, want := range map[string]uint64{"downstream_queue_drops": 1, "wintun_ring_full_drops": 7, "adapter_write_errors": wantErr, "mux_queue_drops": 0} {
			if got, ok := v.D[key]; !ok || got != want {
				t.Fatalf("%s: got %v, want %d", key, v.D, want)
			}
		}
	}
	check(0)
	a.release()
	a.expect(t, 1)
	a.expect(t, 2)
	a.expect(t, 3)
	for _, b := range []byte{0, 5} {
		if err := port.WritePacket([]byte{b}); err != nil {
			t.Fatal(err)
		}
	}
	a.expect(t, 5)
	check(1)
	cancel()
	select {
	case <-d.stopped:
	case <-time.After(time.Second):
		t.Fatal("writer did not exit")
	}
	if d.WritePacket([]byte{6}) != context.Canceled {
		t.Fatal("accepted packet after shutdown")
	}
}
