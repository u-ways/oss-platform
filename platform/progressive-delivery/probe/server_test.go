package main

import (
	"bytes"
	"context"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func env(m map[string]string) func(string) string {
	return func(k string) string { return m[k] }
}

func get(t *testing.T, h http.Handler, path string) *httptest.ResponseRecorder {
	t.Helper()
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
	return rec
}

func TestEverySecondRequestFails(t *testing.T) {
	h := newProbe(config{version: "1.2.0", faultEvery: 2, pod: "p-1"}).handler()
	errors := 0
	for i := 0; i < 10; i++ {
		rec := get(t, h, "/")
		switch rec.Code {
		case http.StatusInternalServerError:
			errors++
		case http.StatusOK:
		default:
			t.Fatalf("request %d: status %d", i, rec.Code)
		}
		var body map[string]string
		if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil || body["version"] != "1.2.0" || body["pod"] != "p-1" {
			t.Fatalf("request %d: body %q", i, rec.Body.String())
		}
		if rec := get(t, h, "/health"); rec.Code != http.StatusOK {
			t.Fatalf("/health answered %d during the faults", rec.Code)
		}
	}
	if errors != 5 {
		t.Fatalf("got %d status-500 responses, want 5", errors)
	}
}

func TestMetricsCountByStatus(t *testing.T) {
	h := newProbe(config{version: "1.0.0", faultEvery: 2}).handler()
	for i := 0; i < 5; i++ { // 1:200 2:500 3:200 4:500 5:200
		get(t, h, "/")
	}
	get(t, h, "/health")
	get(t, h, "/health/liveness")
	get(t, h, "/metrics")
	body := get(t, h, "/metrics").Body.String()
	for _, want := range []string{
		`http_requests_total{method="GET",path="/",status="200"} 3`,
		`http_requests_total{method="GET",path="/",status="500"} 2`,
		`rollout_probe_build_info{version="1.0.0"} 1`,
		"# TYPE http_requests_total counter",
	} {
		if !strings.Contains(body, want) {
			t.Errorf("metrics lack %q:\n%s", want, body)
		}
	}
	if n := strings.Count(body, "\nhttp_requests_total{"); n != 2 {
		t.Errorf("%d request series, want 2: health or metrics requests were counted:\n%s", n, body)
	}
}

func TestNoFaultsWithoutFaultEvery(t *testing.T) {
	h := newProbe(config{version: "1.0.0"}).handler()
	for i := 0; i < 20; i++ {
		if rec := get(t, h, "/"); rec.Code != http.StatusOK {
			t.Fatalf("request %d: status %d", i, rec.Code)
		}
	}
}

func TestOtherPathsAndMethods(t *testing.T) {
	h := newProbe(config{version: "1.0.0"}).handler()
	if rec := get(t, h, "/nope"); rec.Code != http.StatusNotFound {
		t.Fatalf("/nope answered %d", rec.Code)
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest("BREW", "/", nil))
	body := get(t, h, "/metrics").Body.String()
	for _, want := range []string{
		`http_requests_total{method="GET",path="other",status="404"} 1`,
		`http_requests_total{method="other",path="/",status="200"} 1`,
	} {
		if !strings.Contains(body, want) {
			t.Errorf("metrics lack %q:\n%s", want, body)
		}
	}
}

func TestHealthBodies(t *testing.T) {
	h := newProbe(config{version: "2.0.0"}).handler()
	if got := strings.TrimSpace(get(t, h, "/health").Body.String()); got != `{"status":"UP","version":"2.0.0"}` {
		t.Errorf("/health body %s", got)
	}
	if got := strings.TrimSpace(get(t, h, "/health/liveness").Body.String()); got != `{"status":"UP"}` {
		t.Errorf("/health/liveness body %s", got)
	}
}

func TestConfigFromEnv(t *testing.T) {
	cfg, err := configFromEnv(env(nil))
	if err != nil || cfg.version != "unknown" || cfg.port != "8080" || cfg.faultEvery != 0 {
		t.Fatalf("defaults: %+v %v", cfg, err)
	}
	cfg, err = configFromEnv(env(map[string]string{"APP_VERSION": "1.1.0", "PORT": "9000", "FAULT_EVERY": "3", "HOSTNAME": "pod-a"}))
	if err != nil || cfg.version != "1.1.0" || cfg.port != "9000" || cfg.faultEvery != 3 || cfg.pod != "pod-a" {
		t.Fatalf("set: %+v %v", cfg, err)
	}
	for _, bad := range []map[string]string{{"PORT": "http"}, {"PORT": "0"}, {"FAULT_EVERY": "-1"}, {"FAULT_EVERY": "x"}} {
		if _, err := configFromEnv(env(bad)); err == nil {
			t.Errorf("%v: no error", bad)
		}
	}
}

func TestServeStopsGracefully(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	var logs bytes.Buffer
	done := make(chan error, 1)
	go func() { done <- serveOn(ctx, ln, config{version: "1.0.0", port: "0"}, &logs) }()
	url := "http://" + ln.Addr().String() + "/health"
	var resp *http.Response
	for i := 0; i < 50; i++ {
		if resp, err = http.Get(url); err == nil {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("serve returned %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("serve did not stop")
	}
	if !strings.Contains(logs.String(), "stopped") {
		t.Errorf("logs: %s", logs.String())
	}
}

func TestServeReportsListenErrors(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	_, port, _ := net.SplitHostPort(ln.Addr().String())
	if err := serve(context.Background(), config{port: port}, &bytes.Buffer{}); err == nil {
		t.Fatal("serve on a busy port returned no error")
	}
}
