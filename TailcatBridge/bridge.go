package main

/*
#include <stdint.h>
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"

	"github.com/tailscale/tailcat"
	"tailscale.com/types/key"
)

type proxySession struct {
	id         string
	client     *tailcat.Client
	listener   net.Listener
	port       int
	remotePort uint16
	ctx        context.Context
	cancel     context.CancelFunc
	closed     atomic.Bool
	wg         sync.WaitGroup
}

var (
	sessionsMu sync.Mutex
	sessions   = make(map[string]*proxySession)
	nextID     atomic.Uint64
)

func jsonCString(v any) *C.char {
	b, err := json.Marshal(v)
	if err != nil {
		return C.CString(`{"error":"marshal failed"}`)
	}
	return C.CString(string(b))
}

func errorCString(err error) *C.char {
	return jsonCString(map[string]any{"error": err.Error()})
}

func parsePrivateKey(raw string) (key.NodePrivate, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return key.NodePrivate{}, errors.New("empty private key")
	}
	var priv key.NodePrivate
	if err := priv.UnmarshalText([]byte(trimmed)); err != nil {
		return key.NodePrivate{}, fmt.Errorf("invalid private key: %w", err)
	}
	return priv, nil
}

//export tcb_generate_key
func tcb_generate_key() *C.char {
	priv := key.NewNode()
	privText, err := priv.MarshalText()
	if err != nil {
		return errorCString(err)
	}
	pubText, err := priv.Public().MarshalText()
	if err != nil {
		return errorCString(err)
	}
	return jsonCString(map[string]string{
		"privateKey": string(privText),
		"publicKey":  string(pubText),
	})
}

//export tcb_public_key
func tcb_public_key(privKeyCStr *C.char) *C.char {
	if privKeyCStr == nil {
		return errorCString(errors.New("nil private key"))
	}
	priv, err := parsePrivateKey(C.GoString(privKeyCStr))
	if err != nil {
		return errorCString(err)
	}
	pubText, err := priv.Public().MarshalText()
	if err != nil {
		return errorCString(err)
	}
	return jsonCString(map[string]string{"publicKey": string(pubText)})
}

//export tcb_start_proxy
func tcb_start_proxy(privKeyCStr *C.char, serverAddrCStr *C.char, remotePort C.uint16_t) *C.char {
	if privKeyCStr == nil || serverAddrCStr == nil {
		return errorCString(errors.New("nil argument"))
	}
	priv, err := parsePrivateKey(C.GoString(privKeyCStr))
	if err != nil {
		return errorCString(err)
	}
	addrStr := strings.TrimSpace(C.GoString(serverAddrCStr))
	if addrStr == "" || !strings.HasPrefix(addrStr, "tc") {
		return errorCString(errors.New("invalid tailcat address"))
	}
	rPort := uint16(remotePort)
	if rPort == 0 {
		return errorCString(errors.New("invalid remote port"))
	}

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return errorCString(fmt.Errorf("listen loopback failed: %w", err))
	}
	tcpAddr, ok := ln.Addr().(*net.TCPAddr)
	if !ok {
		_ = ln.Close()
		return errorCString(errors.New("unexpected listener address"))
	}

	ctx, cancel := context.WithCancel(context.Background())
	client := &tailcat.Client{
		Server: tailcat.Addr(addrStr),
		Key:    priv,
		Logf:   func(string, ...any) {},
	}
	id := fmt.Sprintf("tc-%d", nextID.Add(1))
	sess := &proxySession{
		id:         id,
		client:     client,
		listener:   ln,
		port:       tcpAddr.Port,
		remotePort: rPort,
		ctx:        ctx,
		cancel:     cancel,
	}

	sessionsMu.Lock()
	sessions[id] = sess
	sessionsMu.Unlock()

	sess.wg.Add(1)
	go sess.acceptLoop()

	return jsonCString(map[string]any{
		"id":   id,
		"port": tcpAddr.Port,
	})
}

func (s *proxySession) acceptLoop() {
	defer s.wg.Done()
	for {
		localConn, err := s.listener.Accept()
		if err != nil {
			if s.closed.Load() || errors.Is(err, net.ErrClosed) {
				return
			}
			continue
		}
		s.wg.Add(1)
		go s.handleConn(localConn)
	}
}

func (s *proxySession) handleConn(localConn net.Conn) {
	defer s.wg.Done()
	defer localConn.Close()

	dialCtx, dialCancel := context.WithTimeout(s.ctx, 12*time.Second)
	remoteConn, err := s.client.DialTCPPort(dialCtx, s.remotePort)
	dialCancel()
	if err != nil {
		return
	}
	defer remoteConn.Close()

	// Cancel blocked copies when the session shuts down.
	stopWatch := make(chan struct{})
	defer close(stopWatch)
	go func() {
		select {
		case <-s.ctx.Done():
			_ = localConn.Close()
			_ = remoteConn.Close()
		case <-stopWatch:
		}
	}()

	var copyWG sync.WaitGroup
	copyWG.Add(2)

	go func() {
		defer copyWG.Done()
		_, _ = io.Copy(remoteConn, localConn)
		if cw, ok := remoteConn.(interface{ CloseWrite() error }); ok {
			_ = cw.CloseWrite()
		}
	}()

	go func() {
		defer copyWG.Done()
		_, _ = io.Copy(localConn, remoteConn)
		if cw, ok := localConn.(interface{ CloseWrite() error }); ok {
			_ = cw.CloseWrite()
		}
	}()

	copyWG.Wait()
}

//export tcb_status
func tcb_status(idCStr *C.char) *C.char {
	if idCStr == nil {
		return errorCString(errors.New("nil id"))
	}
	id := C.GoString(idCStr)
	sessionsMu.Lock()
	sess, ok := sessions[id]
	sessionsMu.Unlock()
	if !ok || sess.closed.Load() {
		return jsonCString(map[string]any{"running": false, "path": "unknown"})
	}

	ctx, cancel := context.WithTimeout(sess.ctx, 4*time.Second)
	defer cancel()

	res, err := sess.client.DiscoPing(ctx)
	if err != nil {
		return jsonCString(map[string]any{
			"running": true,
			"path":    "unknown",
			"error":   err.Error(),
		})
	}
	path := "unknown"
	endpoint := ""
	if res.Endpoint != "" {
		path = "direct"
		endpoint = res.Endpoint
	} else if res.DERPRegionID != 0 {
		path = "relay"
		endpoint = res.DERPRegionCode
	}
	return jsonCString(map[string]any{
		"running":   true,
		"path":      path,
		"endpoint":  endpoint,
		"region":    res.DERPRegionID,
		"latencyMs": int(res.LatencySeconds * 1000),
	})
}

//export tcb_stop_proxy
func tcb_stop_proxy(idCStr *C.char) {
	if idCStr == nil {
		return
	}
	id := C.GoString(idCStr)
	sessionsMu.Lock()
	sess, ok := sessions[id]
	if ok {
		delete(sessions, id)
	}
	sessionsMu.Unlock()
	if !ok {
		return
	}
	sess.closed.Store(true)
	sess.cancel()
	_ = sess.listener.Close()
	_ = sess.client.Close()
	// Wait briefly off-critical-path for goroutines to unwind.
	go sess.wg.Wait()
}

//export tcb_free
func tcb_free(ptr *C.char) {
	if ptr != nil {
		C.free(unsafe.Pointer(ptr))
	}
}

func main() {}
