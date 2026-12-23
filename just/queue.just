# Exercise payment receipt delivery against an isolated loopback JetStream server
[group('check')]
test-queue:
    scripts/queue/test-queue.sh

# Validate the receipt contract, manifests, permissions and lifecycle without a cluster
[group('check')]
check-queue:
    scripts/queue/check-queue.sh

# Show the development resources offline using illustrative namespace names
[group('info')]
plan-queue:
    @scripts/queue/queue.sh plan

# Inspect the actual cells with --dry-run or install the development example with --apply
[group('server')]
[positional-arguments]
install-queue *args:
    @scripts/on-server.sh {{ recipe_name() }} --run scripts/queue/queue.sh install -- "$@"

# Check queue, credentials and catalogue links without sending or receiving work
[group('server')]
[positional-arguments]
verify-queue *args:
    @scripts/on-server.sh {{ recipe_name() }} --run scripts/queue/queue.sh verify -- "$@"

# Run one Payments publisher or worker, or prove interruption and redelivery on an empty queue
[group('server')]
[positional-arguments]
run-receipt *args:
    @scripts/on-server.sh {{ recipe_name() }} --run scripts/queue/queue.sh run -- "$@"

# Preview removal with --dry-run or withdraw a drained queue with --apply (retain storage by default)
[group('server')]
[positional-arguments]
remove-queue *args:
    @scripts/on-server.sh {{ recipe_name() }} --run scripts/queue/queue.sh remove -- "$@"
