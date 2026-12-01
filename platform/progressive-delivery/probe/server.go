package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// config is the server's environment: APP_VERSION, PORT, FAULT_EVERY and HOSTNAME.
type config struct {
	version    string
	port       string
	faultEvery uint64
	pod        string
}

func configFromEnv(getenv func(string) string) (config, error) {
	cfg := config{version: getenv("APP_VERSION"), port: getenv("PORT"), pod: getenv("HOSTNAME")}
	if cfg.version == "" {
		cfg.version = "unknown"
	}
	if cfg.port == "" {
		cfg.port = "8080"
	}
	if p, err := strconv.Atoi(cfg.port); err != nil || p < 1 || p > 65535 {
		return cfg, fmt.Errorf("PORT=%q is not a port number", cfg.port)
	}
	if raw := getenv("FAULT_EVERY"); raw != "" {
		n, err := strconv.ParseUint(raw, 10, 32)
		if err != nil {
			return cfg, fmt.Errorf("FAULT_EVERY=%q is not a whole number >= 0", raw)
		}
		cfg.faultEvery = n
	}
	return cfg, nil
}

// counterKey labels one http_requests_total series.
type counterKey struct {
	method, path, status string
}

// probe serves the endpoints. Health and metrics requests are never faulted and never counted,
// so kubelet probes and scrapes cannot dilute the error rate the canary analysis measures.
type probe struct {
	cfg      config
	served   atomic.Uint64 // every request that can be faulted, for FAULT_EVERY
	mu       sync.Mutex
	counters map[counterKey]uint64
}

func newProbe(cfg config) *probe {
	return &probe{cfg: cfg, counters: map[counterKey]uint64{}}
}

func (p *probe) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/health", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "UP", "version": p.cfg.version})
	})
	mux.HandleFunc("/health/liveness", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "UP"})
	})
	mux.HandleFunc("/metrics", p.metrics)
	mux.HandleFunc("/", p.app)
	return mux
}

// app answers every other path: "/" with the version and pod, anything else with 404. Every
// FAULT_EVERY-th of these requests returns 500 with the same body instead.
func (p *probe) app(w http.ResponseWriter, r *http.Request) {
	n := p.served.Add(1)
	path, status := "other", http.StatusNotFound
	var body any = map[string]string{"error": "not found", "version": p.cfg.version}
	if r.URL.Path == "/" {
		path, status = "/", http.StatusOK
		body = map[string]string{"version": p.cfg.version, "pod": p.cfg.pod}
	}
	if p.cfg.faultEvery > 0 && n%p.cfg.faultEvery == 0 {
		status = http.StatusInternalServerError
	}
	p.count(counterKey{method: methodLabel(r.Method), path: path, status: strconv.Itoa(status)})
	writeJSON(w, status, body)
}

func (p *probe) count(k counterKey) {
	p.mu.Lock()
	p.counters[k]++
	p.mu.Unlock()
}

// methodLabel keeps the method label's values bounded.
func methodLabel(m string) string {
	switch m {
	case http.MethodGet, http.MethodHead, http.MethodPost, http.MethodPut, http.MethodPatch, http.MethodDelete, http.MethodOptions:
		return m
	}
	return "other"
}

func (p *probe) metrics(w http.ResponseWriter, _ *http.Request) {
	p.mu.Lock()
	keys := make([]counterKey, 0, len(p.counters))
	for k := range p.counters {
		keys = append(keys, k)
	}
	values := make(map[counterKey]uint64, len(keys))
	for _, k := range keys {
		values[k] = p.counters[k]
	}
	p.mu.Unlock()
	sort.Slice(keys, func(i, j int) bool {
		a, b := keys[i], keys[j]
		if a.method != b.method {
			return a.method < b.method
		}
		if a.path != b.path {
			return a.path < b.path
		}
		return a.status < b.status
	})

	var b strings.Builder
	b.WriteString("# HELP http_requests_total Requests served, by method, path and status; health and metrics requests are not counted.\n")
	b.WriteString("# TYPE http_requests_total counter\n")
	for _, k := range keys {
		fmt.Fprintf(&b, "http_requests_total{method=%q,path=%q,status=%q} %d\n", k.method, k.path, k.status, values[k])
	}
	b.WriteString("# HELP rollout_probe_build_info The probe's APP_VERSION.\n")
	b.WriteString("# TYPE rollout_probe_build_info gauge\n")
	fmt.Fprintf(&b, "rollout_probe_build_info{version=%q} 1\n", p.cfg.version)
	w.Header().Set("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
	_, _ = io.WriteString(w, b.String())
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}

// serve listens on cfg.port until ctx ends, then drains open requests for up to 10 seconds.
func serve(ctx context.Context, cfg config, logw io.Writer) error {
	ln, err := net.Listen("tcp", ":"+cfg.port)
	if err != nil {
		return err
	}
	return serveOn(ctx, ln, cfg, logw)
}

func serveOn(ctx context.Context, ln net.Listener, cfg config, logw io.Writer) error {
	srv := &http.Server{Handler: newProbe(cfg).handler(), ReadHeaderTimeout: 5 * time.Second}
	errs := make(chan error, 1)
	go func() { errs <- srv.Serve(ln) }()
	fmt.Fprintf(logw, "rollout-probe %s listening on %s (FAULT_EVERY=%d)\n", cfg.version, ln.Addr(), cfg.faultEvery)
	select {
	case err := <-errs:
		return err
	case <-ctx.Done():
	}
	shutdown, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(shutdown); err != nil {
		return err
	}
	if err := <-errs; !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	fmt.Fprintln(logw, "rollout-probe stopped")
	return nil
}
