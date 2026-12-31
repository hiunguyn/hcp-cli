// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

package controlclient

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

type spyRoundTripper struct {
	gotUA  string
	closed bool
}

func (s *spyRoundTripper) RoundTrip(req *http.Request) (*http.Response, error) {
	s.gotUA = req.Header.Get("User-Agent")
	return httptest.NewRecorder().Result(), nil
}

func (s *spyRoundTripper) CloseIdleConnections() {
	s.closed = true
}

func TestCustomUARoundTripper(t *testing.T) {
	spy := &spyRoundTripper{}
	rt := &customUARoundTripper{base: spy, ua: "curl/8.5.0"}

	req := httptest.NewRequest(http.MethodGet, "https://example.invalid/key", nil)
	req.Header.Set("User-Agent", "original")
	resp, err := rt.RoundTrip(req)
	if err != nil {
		t.Fatalf("RoundTrip: %v", err)
	}
	resp.Body.Close()

	if spy.gotUA != "curl/8.5.0" {
		t.Fatalf("got User-Agent %q, want %q", spy.gotUA, "curl/8.5.0")
	}
	if req.Header.Get("User-Agent") != "original" {
		t.Fatalf("original request mutated: %q", req.Header.Get("User-Agent"))
	}

	rt.CloseIdleConnections()
	if !spy.closed {
		t.Fatal("CloseIdleConnections was not forwarded")
	}
}
