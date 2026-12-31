package main

import (
	"bytes"
	"encoding/hex"
	"errors"
	"net"
	"net/netip"
	"strconv"
	"sync/atomic"
	"syscall"
	"time"

	"golang.org/x/crypto/curve25519"
	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

// Packets from the server. A dead site is not a dead tunnel.
var heard atomic.Uint64

// WireGuard normally listens and roams. Here even a peer update cannot
// change the destination. Only read/write on a connected descriptor exist.
type wire struct {
	socket net.Conn
	peer   conn.StdNetEndpoint
	open   bool
	tries  atomic.Int32
}

func (w *wire) BatchSize() int       { return 1 }
func (w *wire) SetMark(uint32) error { return syscall.EINVAL }
func (w *wire) ParseEndpoint(s string) (conn.Endpoint, error) {
	if s != w.peer.String() {
		return nil, syscall.EINVAL
	}
	return &w.peer, nil
}
func (w *wire) Open(port uint16) ([]conn.ReceiveFunc, uint16, error) {
	if port != 0 || w.open {
		return nil, 0, syscall.EINVAL
	}
	w.open = true
	return []conn.ReceiveFunc{w.receive}, 0, nil
}
func (w *wire) Close() error {
	// Up calls Close before the first Open.
	if !w.open {
		return nil
	}
	return w.socket.Close()
}
func (w *wire) Send(bufs [][]byte, ep conn.Endpoint) error {
	if ep != &w.peer || len(bufs) != 1 {
		return syscall.EINVAL
	}
	bounded()
	// WireGuard repeats an unanswered handshake every five seconds.
	// Four in a row with no packet from the server mean a lost tunnel.
	if bufs[0][0] == device.MessageInitiationType && w.tries.Add(1) > 3 {
		stop()
	}
	if _, err := w.socket.Write(bufs[0]); errors.Is(err, syscall.EADDRNOTAVAIL) {
		stop() // Our own address has gone. Only a new socket can help.
	}
	return nil // Any other failure is one lost packet, as when a queue is full.
}
func (w *wire) receive(bufs [][]byte, sizes []int, peers []conn.Endpoint) (int, error) {
	n, err := w.socket.Read(bufs[0])
	bounded()
	if err != nil && !errors.Is(err, net.ErrClosed) {
		time.Sleep(250 * time.Millisecond)
		return 0, nil
	}
	heard.Add(1)
	w.tries.Store(0)
	sizes[0], peers[0] = n, &w.peer
	return 1, err
}

func (p *policy) start(socket net.Conn, keys []byte) *netstack.Net {
	defer clear(keys)
	sk := (*device.NoisePrivateKey)(keys[:32])
	pk := (*device.NoisePublicKey)(keys[32:keyPairSize])
	if sk.IsZero() || pk.IsZero() {
		return nil
	}
	// Reject invalid peer points without making another copy of our secret.
	if _, err := curve25519.X25519(curve25519.Basepoint, pk[:]); err != nil {
		return nil
	}
	tun, stack, err := netstack.CreateNetTUN(p.local, p.dns, p.mtu)
	if err != nil {
		return nil
	}
	w := &wire{socket: socket, peer: conn.StdNetEndpoint{AddrPort: p.server}}
	d := device.NewDevice(tun, w, device.NewLogger(device.LogLevelSilent, ""))
	if d.SetPrivateKey(*sk) != nil {
		return nil
	}
	clear(sk[:])
	config := p.peerConfig(keys)
	defer clear(config)
	if d.IpcSetOperation(bytes.NewReader(config)) != nil || d.LookupPeer(*pk) == nil || d.Up() != nil {
		return nil
	}
	return stack
}

func (p *policy) peerConfig(keys []byte) []byte {
	config := "public_key=" + hex.EncodeToString(keys[32:keyPairSize]) + "\nendpoint=" + p.server.String() +
		"\npersistent_keepalive_interval=" + strconv.Itoa(p.keep) + "\n"
	for _, a := range p.local {
		config += "allowed_ip=" + netip.PrefixFrom(a, 0).Masked().String() + "\n"
	}
	if len(keys) == keyPairSize {
		return []byte(config)
	}
	// Keep the hex secret out of the immutable settings string.
	config += "preshared_key="
	out := append(make([]byte, 0, len(config)+65), config...)
	return append(hex.AppendEncode(out, keys[keyPairSize+1:sharedEnd]), '\n')
}
