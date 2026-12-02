// Command rollout-probe is the platform's canary drill workload (design D9 of
// add-progressive-delivery). With no arguments it serves HTTP; "load" sends traffic to a URL
// and prints a JSON summary. It uses the Go standard library only.
package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()
	os.Exit(run(ctx, os.Args[1:], os.Getenv, os.Stdout, os.Stderr))
}

// run dispatches to the server or to load mode and returns the process exit code.
func run(ctx context.Context, args []string, getenv func(string) string, stdout, stderr io.Writer) int {
	if len(args) > 0 && args[0] == "load" {
		return runLoad(ctx, args[1:], stdout, stderr)
	}
	if len(args) > 0 {
		fmt.Fprintf(stderr, "usage: rollout-probe [load -url URL (-requests N | -duration D) [-rate R] [-timeout T]]\n")
		return 2
	}
	cfg, err := configFromEnv(getenv)
	if err != nil {
		fmt.Fprintf(stderr, "rollout-probe: %v\n", err)
		return 2
	}
	if err := serve(ctx, cfg, stderr); err != nil {
		fmt.Fprintf(stderr, "rollout-probe: %v\n", err)
		return 1
	}
	return 0
}
