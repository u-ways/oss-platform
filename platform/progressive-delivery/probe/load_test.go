package main

import (
	"bytes"
	"context"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// countingServer serves the probe handler and counts new TCP connections.
func countingServer(t *testing.T, cfg config) (*httptest.Server, *atomic.Int64) {
	t.Helper()
	var conns atomic.Int64
	srv := httptest.NewUnstartedServer(newProbe(cfg).handler())
	srv.Config.ConnState = func(_ net.Conn, s http.ConnState) {
		if s == http.StateNew {
			conns.Add(1)
		}
	}
	srv.Start()
	t.Cleanup(srv.Close)
	return srv, &conns
}

func TestLoadCountsVersionsAndStatuses(t *testing.T) {
	a, connsA := countingServer(t, config{version: "1.0.0"})
	b, connsB := countingServer(t, config{version: "1.1.0", faultEvery: 2})
	client := newLoadClient(2*time.Second, nil)
	opts := loadOptions{requests: 6, rate: 200, timeout: 2 * time.Second}

	opts.url = a.URL + "/"
	sa := load(context.Background(), opts, client)
	opts.url = b.URL + "/"
	sb := load(context.Background(), opts, client)

	if sa.Requests != 6 || sa.Errors != 0 || sa.Status["200"] != 6 || sa.Version["1.0.0"] != 6 {
		t.Errorf("server a summary %+v", sa)
	}
	if sb.Requests != 6 || sb.Status["200"] != 3 || sb.Status["500"] != 3 || sb.Version["1.1.0"] != 6 {
		t.Errorf("server b summary %+v", sb)
	}
	if connsA.Load() != 6 || connsB.Load() != 6 {
		t.Errorf("connections a=%d b=%d, want one per request (6 each)", connsA.Load(), connsB.Load())
	}
}

func TestLoadDuration(t *testing.T) {
	srv, conns := countingServer(t, config{version: "1.0.0"})
	s := load(context.Background(), loadOptions{url: srv.URL, duration: 300 * time.Millisecond, rate: 20, timeout: time.Second},
		newLoadClient(time.Second, nil))
	if s.Requests < 3 || s.Requests > 10 || int64(s.Requests) != conns.Load() {
		t.Errorf("summary %+v with %d connections", s, conns.Load())
	}
}

func TestLoadCountsTransportErrorsAndUnknownVersions(t *testing.T) {
	plain := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("hello")) }))
	defer plain.Close()
	s := load(context.Background(), loadOptions{url: plain.URL, requests: 2, rate: 100, timeout: time.Second}, newLoadClient(time.Second, nil))
	if s.Version["unknown"] != 2 || s.Status["200"] != 2 {
		t.Errorf("plain summary %+v", s)
	}
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	addr := ln.Addr().String()
	ln.Close()
	s = load(context.Background(), loadOptions{url: "http://" + addr, requests: 2, rate: 100, timeout: time.Second}, newLoadClient(time.Second, nil))
	if s.Errors != 2 || s.Requests != 2 {
		t.Errorf("closed-port summary %+v", s)
	}
	s = load(context.Background(), loadOptions{url: "http://bad host", requests: 1, rate: 100, timeout: time.Second}, newLoadClient(time.Second, nil))
	if s.Errors != 1 {
		t.Errorf("bad-url summary %+v", s)
	}
}

func TestLoadStopsWhenCancelled(t *testing.T) {
	srv, _ := countingServer(t, config{version: "1.0.0"})
	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Millisecond)
	defer cancel()
	s := load(ctx, loadOptions{url: srv.URL, requests: 1000, rate: 10, timeout: time.Second}, newLoadClient(time.Second, nil))
	if s.Requests >= 10 {
		t.Errorf("load ran on after cancel: %+v", s)
	}
}

func TestRunLoadPrintsJSON(t *testing.T) {
	srv, _ := countingServer(t, config{version: "3.0.0"})
	var out, errw bytes.Buffer
	code := run(context.Background(), []string{"load", "-url", srv.URL + "/", "-requests", "4", "-rate", "100"}, env(nil), &out, &errw)
	if code != 0 {
		t.Fatalf("exit %d: %s", code, errw.String())
	}
	var s summary
	if err := json.Unmarshal(out.Bytes(), &s); err != nil || s.Requests != 4 || s.Version["3.0.0"] != 4 {
		t.Fatalf("output %q (%v)", out.String(), err)
	}
}

func TestParseLoadRejectsBadOptions(t *testing.T) {
	for _, args := range [][]string{
		{},
		{"-url", "http://x"},
		{"-url", "http://x", "-requests", "1", "-duration", "1s"},
		{"-url", "http://x", "-requests", "-1"},
		{"-url", "http://x", "-requests", "1", "-rate", "0"},
		{"-url", "http://x", "-requests", "1", "-timeout", "0s"},
		{"-url", "http://x", "-requests", "1", "-warmup", "-1s"},
		{"-bogus"},
	} {
		var errw bytes.Buffer
		if code := runLoad(context.Background(), args, &bytes.Buffer{}, &errw); code != 2 {
			t.Errorf("%v: exit %d", args, code)
		}
	}
}

func TestRunUsageAndConfigErrors(t *testing.T) {
	var errw bytes.Buffer
	if code := run(context.Background(), []string{"serve"}, env(nil), &bytes.Buffer{}, &errw); code != 2 || !strings.Contains(errw.String(), "usage") {
		t.Errorf("unknown argument: exit %d, %s", code, errw.String())
	}
	if code := run(context.Background(), nil, env(map[string]string{"PORT": "x"}), &bytes.Buffer{}, &errw); code != 2 {
		t.Errorf("bad PORT: exit %d", code)
	}
}

func TestRunServesUntilCancelled(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	_, port, _ := net.SplitHostPort(ln.Addr().String())
	ln.Close()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan int, 1)
	go func() { done <- run(ctx, nil, env(map[string]string{"PORT": port}), &bytes.Buffer{}, &bytes.Buffer{}) }()
	for i := 0; i < 50; i++ {
		if resp, err := http.Get("http://127.0.0.1:" + port + "/health/liveness"); err == nil {
			resp.Body.Close()
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	cancel()
	if code := <-done; code != 0 {
		t.Fatalf("exit %d", code)
	}
	busy, err := net.Listen("tcp", ":0")
	if err != nil {
		t.Fatal(err)
	}
	defer busy.Close()
	_, port, _ = net.SplitHostPort(busy.Addr().String())
	if code := run(context.Background(), nil, env(map[string]string{"PORT": port}), &bytes.Buffer{}, &bytes.Buffer{}); code != 1 {
		t.Errorf("busy port: exit %d", code)
	}
}

func TestWarmupWaitsForAnAnswerAndIsNotCounted(t *testing.T) {
	srv, conns := countingServer(t, config{version: "1.0.0"})
	var out, errw bytes.Buffer
	code := run(context.Background(), []string{"load", "-url", srv.URL + "/", "-requests", "3", "-rate", "100", "-warmup", "2s"}, env(nil), &out, &errw)
	if code != 0 || errw.Len() != 0 {
		t.Fatalf("exit %d: %s", code, errw.String())
	}
	var s summary
	if err := json.Unmarshal(out.Bytes(), &s); err != nil || s.Requests != 3 || s.Version["1.0.0"] != 3 {
		t.Fatalf("output %q (%v)", out.String(), err)
	}
	if conns.Load() != 4 {
		t.Errorf("%d connections, want 3 counted requests plus 1 warm-up", conns.Load())
	}
}

func TestWarmupGivesUpAndTheLoadStillRuns(t *testing.T) {
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	addr := ln.Addr().String()
	ln.Close()
	var out, errw bytes.Buffer
	code := run(context.Background(), []string{"load", "-url", "http://" + addr, "-requests", "1", "-warmup", "300ms", "-timeout", "200ms"}, env(nil), &out, &errw)
	if code != 0 || !strings.Contains(errw.String(), "no answer during the 300ms warm-up") {
		t.Fatalf("exit %d: %s", code, errw.String())
	}
	var s summary
	if err := json.Unmarshal(out.Bytes(), &s); err != nil || s.Errors != 1 {
		t.Fatalf("output %q (%v)", out.String(), err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := warmup(ctx, newLoadClient(time.Second, nil), "http://"+addr, time.Minute); err == nil {
		t.Error("a cancelled warm-up returned no error")
	}
}
