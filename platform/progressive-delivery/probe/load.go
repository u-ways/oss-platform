package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"sync"
	"time"
)

// summary is load mode's JSON output.
type summary struct {
	Requests int            `json:"requests"`
	Errors   int            `json:"errors"`
	Status   map[string]int `json:"status"`
	Version  map[string]int `json:"version"`
}

type loadOptions struct {
	url      string
	requests int
	duration time.Duration
	rate     float64
	timeout  time.Duration
	warmup   time.Duration
}

func parseLoad(args []string, stderr io.Writer) (loadOptions, error) {
	var o loadOptions
	fs := flag.NewFlagSet("load", flag.ContinueOnError)
	fs.SetOutput(stderr)
	fs.StringVar(&o.url, "url", "", "the URL to send GET requests to (required)")
	fs.IntVar(&o.requests, "requests", 0, "send this many requests")
	fs.DurationVar(&o.duration, "duration", 0, "send requests for this long (instead of -requests)")
	fs.Float64Var(&o.rate, "rate", 10, "requests per second")
	fs.DurationVar(&o.timeout, "timeout", 2*time.Second, "per-request timeout")
	fs.DurationVar(&o.warmup, "warmup", 0, "before counting, retry the URL until it answers or this long has passed")
	if err := fs.Parse(args); err != nil {
		return o, err
	}
	switch {
	case o.url == "":
		return o, fmt.Errorf("-url is required")
	case (o.requests > 0) == (o.duration > 0):
		return o, fmt.Errorf("give exactly one of -requests N or -duration D")
	case o.requests < 0 || o.duration < 0:
		return o, fmt.Errorf("-requests and -duration must be positive")
	case o.rate <= 0:
		return o, fmt.Errorf("-rate must be positive")
	case o.timeout <= 0:
		return o, fmt.Errorf("-timeout must be positive")
	case o.warmup < 0:
		return o, fmt.Errorf("-warmup must not be negative")
	}
	return o, nil
}

func runLoad(ctx context.Context, args []string, stdout, stderr io.Writer) int {
	o, err := parseLoad(args, stderr)
	if err != nil {
		fmt.Fprintf(stderr, "rollout-probe load: %v\n", err)
		return 2
	}
	client := newLoadClient(o.timeout, nil)
	if o.warmup > 0 {
		if err := warmup(ctx, client, o.url, o.warmup); err != nil {
			fmt.Fprintf(stderr, "rollout-probe load: no answer during the %s warm-up: %v\n", o.warmup, err)
		}
	}
	s := load(ctx, o, client)
	if err := json.NewEncoder(stdout).Encode(s); err != nil {
		return 1
	}
	return 0
}

// newLoadClient opens a new TCP connection for every request, so the cluster's Service picks a
// pod per request and the version split is visible. A kept-alive connection pins one pod.
func newLoadClient(timeout time.Duration, transport *http.Transport) *http.Client {
	if transport == nil {
		transport = http.DefaultTransport.(*http.Transport).Clone()
	}
	transport.DisableKeepAlives = true
	return &http.Client{Timeout: timeout, Transport: transport}
}

// load sends requests at o.rate until o.requests were sent or o.duration has passed (or ctx
// ends), waits for the answers and summarises them by status and by reported version.
func load(ctx context.Context, o loadOptions, client *http.Client) summary {
	s := summary{Status: map[string]int{}, Version: map[string]int{}}
	var mu sync.Mutex
	var wg sync.WaitGroup
	interval := time.Duration(float64(time.Second) / o.rate)
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	deadline := time.Now().Add(o.duration)

	for sent := 0; ; sent++ {
		if o.requests > 0 && sent >= o.requests {
			break
		}
		if o.duration > 0 && sent > 0 && !time.Now().Before(deadline) {
			break
		}
		if sent > 0 {
			select {
			case <-ctx.Done():
				wg.Wait()
				return s
			case <-ticker.C:
			}
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			status, version, err := fetch(ctx, client, o.url)
			mu.Lock()
			defer mu.Unlock()
			s.Requests++
			if err != nil {
				s.Errors++
				return
			}
			s.Status[strconv.Itoa(status)]++
			s.Version[version]++
		}()
	}
	wg.Wait()
	return s
}

// warmup retries the URL until it answers (any status) or d has passed. A new pod's first
// packets can be dropped while the cluster's network policies catch up with its address, and
// such a miss is not what a load run measures.
func warmup(ctx context.Context, client *http.Client, url string, d time.Duration) error {
	deadline := time.Now().Add(d)
	for {
		_, _, err := fetch(ctx, client, url)
		if err == nil {
			return nil
		}
		if !time.Now().Before(deadline) || ctx.Err() != nil {
			return err
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(250 * time.Millisecond):
		}
	}
}

// fetch GETs the URL and returns the status and the body's "version" (or "unknown").
func fetch(ctx context.Context, client *http.Client, url string) (int, string, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return 0, "", err
	}
	resp, err := client.Do(req)
	if err != nil {
		return 0, "", err
	}
	defer resp.Body.Close()
	var body struct {
		Version string `json:"version"`
	}
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if json.Unmarshal(raw, &body) != nil || body.Version == "" {
		body.Version = "unknown"
	}
	return resp.StatusCode, body.Version, nil
}
