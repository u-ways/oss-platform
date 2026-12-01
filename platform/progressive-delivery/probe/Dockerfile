# check=skip=InvalidDefaultArgInFrom
# The rollout probe (design D9 of add-progressive-delivery). Build it with
# `just build-rollout-probe`, which passes the two pinned images from versions.env:
#   ROLLOUT_PROBE_GO_IMAGE    the Go builder, by tag and digest
#   ROLLOUT_PROBE_BASE_IMAGE  distroless static nonroot, by tag and digest
# Targets: test (gofmt, vet, tests, an 80% coverage floor), coverage (only the coverage line,
# for `docker build --output`) and the default image: one static binary, UID 65532.
ARG ROLLOUT_PROBE_GO_IMAGE
ARG ROLLOUT_PROBE_BASE_IMAGE

FROM ${ROLLOUT_PROBE_GO_IMAGE} AS build
WORKDIR /src
ENV CGO_ENABLED=0 GOFLAGS=-trimpath GOTOOLCHAIN=local
COPY go.mod ./
COPY *.go ./
RUN go build -ldflags="-s -w" -o /out/rollout-probe .

FROM build AS test
RUN unformatted="$(gofmt -l .)" && { [ -z "$unformatted" ] || { echo "gofmt: $unformatted"; exit 1; }; } \
  && go vet ./... \
  && go test -count=1 -coverprofile=/tmp/cover.out ./... \
  && go tool cover -func=/tmp/cover.out | awk '/^total:/ { sub("%", "", $3); print $3 }' >/coverage.txt \
  && echo "coverage $(cat /coverage.txt)%" \
  && awk '{ exit !($1 >= 80) }' /coverage.txt || { echo "coverage below 80% or a test step failed"; exit 1; }

FROM scratch AS coverage
COPY --from=test /coverage.txt /coverage.txt

FROM ${ROLLOUT_PROBE_BASE_IMAGE}
COPY --from=build /out/rollout-probe /rollout-probe
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/rollout-probe"]
