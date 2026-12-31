package main

import (
	"context"
	"encoding/binary"
	"io"
	"net"
	"net/netip"
	"os"
	"runtime"
	"runtime/debug"
	"runtime/metrics"
	"sync"
	"time"

	"golang.org/x/sys/unix"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

const (
	maxSettings = 4096
	keyPairSize = 64
	sharedEnd   = keyPairSize + 1 + 32 // NUL, raw preshared key, NUL
	maxStreams  = 32
	connectTime = 9 * time.Second
	idleTime    = 15 * time.Minute
	goneTime    = 4 * time.Second
	stallTime   = 30 * time.Second
	maxMemory   = 64 << 20
)

func status(word string) { unix.Write(1, []byte(word+"\n")) }

var stop = sync.OnceFunc(func() { status("stopped"); os.Exit(0) })
var parent = os.Getppid()

// Memory Go holds from macOS now, including retained TCP queues. The highest
// ever reached would count for good against a child that has since recovered.
func held() uint64 {
	m := []metrics.Sample{{Name: "/memory/classes/total:bytes"}, {Name: "/memory/classes/heap/released:bytes"}}
	metrics.Read(m)
	return m[0].Value.Uint64() - m[1].Value.Uint64()
}

var bounded = func() {
	if held() >= maxMemory {
		stop()
	}
}

func watch() {
	k, err := unix.Kqueue()
	ev := []unix.Kevent_t{{Ident: uint64(parent), Filter: unix.EVFILT_PROC, Flags: unix.EV_ADD, Fflags: unix.NOTE_EXIT}}
	for err == nil && os.Getppid() == parent {
		if _, e := unix.Kevent(k, ev, ev, nil); e != unix.EINTR {
			break
		}
	}
	stop()
}

func pipe(fd int) bool {
	var st unix.Stat_t
	return unix.Fstat(fd, &st) == nil && st.Mode&unix.S_IFMT == unix.S_IFIFO
}

func parentSocket(fd int) bool {
	typ, e := unix.GetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_TYPE)
	pid, e1 := unix.GetsockoptInt(fd, unix.SOL_LOCAL, unix.LOCAL_PEERPID)
	cred, e2 := unix.GetsockoptXucred(fd, unix.SOL_LOCAL, unix.LOCAL_PEERCRED)
	addr, _ := unix.Getpeername(fd)
	_, local := addr.(*unix.SockaddrUnix)
	return local && e == nil && typ == unix.SOCK_STREAM && e1 == nil && pid == parent &&
		parent > 1 && os.Getppid() == parent && e2 == nil && int(cred.Uid) == os.Geteuid()
}

func take(fd int) net.Conn {
	f := os.NewFile(uintptr(fd), "socket")
	c, _ := net.FileConn(f)
	f.Close()
	return c
}

func secure() bool {
	runtime.GOMAXPROCS(2)
	debug.SetMemoryLimit(48 << 20)
	debug.SetTraceback("none")
	if !pipe(1) || unix.SetNonblock(1, true) != nil {
		os.Exit(1)
	}
	return unix.Setrlimit(unix.RLIMIT_CORE, &unix.Rlimit{}) == nil && unix.PtraceDenyAttach() == nil &&
		len(os.Args) == 1 && len(os.Environ()) == 0 && pipe(0) && parentSocket(3)
}

func main() {
	if secure() {
		if c, ok := take(4).(*net.UDPConn); ok && c.RemoteAddr() != nil {
			a := c.RemoteAddr().(*net.UDPAddr).AddrPort()
			if run(c, netip.AddrPortFrom(a.Addr().Unmap(), a.Port())) {
				return
			}
		}
	}
	status("refused settings")
}

func run(socket net.Conn, server netip.AddrPort) bool {
	go watch()
	timeout := time.AfterFunc(5*time.Second, func() { status("refused settings"); os.Exit(1) })
	defer timeout.Stop()
	var buf [maxSettings + 1]byte
	defer clear(buf[:])
	n, err := io.ReadFull(os.Stdin, buf[:])
	os.Stdin.Close()
	if err != io.ErrUnexpectedEOF || n <= keyPairSize {
		return false
	}
	// A NUL cannot start a server address. Old engines reject this extension.
	offset := keyPairSize
	if buf[offset] == 0 {
		if n <= sharedEnd+1 || buf[sharedEnd] != 0 {
			return false
		}
		offset = sharedEnd + 1
	}
	p := settings(string(buf[offset:n]))
	if p == nil || p.server != server {
		return false
	}
	stack := p.start(socket, buf[:offset])
	clear(buf[:])
	if stack == nil || !timeout.Stop() {
		return false
	}
	status("ready")
	p.serve(stack)
	stop()
	return true
}

// The only message on fd 3 is one byte with one anonymous stream.
// Fail closed on malformed ancillary data. Process exit releases all rights.
func (p *policy) serve(stack *netstack.Net) {
	slots := make(chan struct{}, maxStreams)
	var tag [1]byte
	oob := make([]byte, unix.CmsgSpace(4))
	for {
		n, m, flags, _, err := unix.Recvmsg(3, tag[:], oob, 0)
		if err == unix.EINTR {
			continue
		}
		if err != nil || n != 1 || tag[0] != 1 || flags&unix.MSG_CTRUNC != 0 || m != len(oob) {
			return
		}
		h, data, _, err := unix.ParseOneSocketControlMessage(oob)
		if err != nil || h.Level != unix.SOL_SOCKET || h.Type != unix.SCM_RIGHTS || len(data) != 4 {
			return
		}
		fd := int(binary.NativeEndian.Uint32(data))
		if !parentSocket(fd) {
			unix.Close(fd)
			continue
		}
		bounded()
		select {
		case slots <- struct{}{}:
			go func() { p.forward(stack, fd); bounded(); <-slots }()
		default:
			unix.Shutdown(fd, unix.SHUT_RDWR)
			unix.Close(fd)
		}
	}
}

func (p *policy) request(r io.Reader) string {
	var b [253]byte
	if _, err := io.ReadFull(r, b[:1]); err != nil || b[0] > 253 {
		return ""
	}
	name := b[:b[0]]
	if _, err := io.ReadFull(r, name); err != nil || !p.allows(string(name)) {
		return ""
	}
	return string(name)
}

func (p *policy) forward(stack *netstack.Net, fd int) {
	c, ok := take(fd).(*net.UnixConn)
	if !ok {
		return
	}
	defer c.Close()
	defer c.CloseWrite() // The sender retains its copy until the reply or EOF.
	c.SetDeadline(time.Now().Add(2 * time.Second))
	host := p.request(c)
	if host == "" {
		return
	}
	deadline := time.Now().Add(connectTime)
	ctx, cancel := context.WithDeadline(context.Background(), deadline)
	defer cancel()
	before := heard.Load()
	answers, err := stack.LookupContextHost(ctx, host)
	if err != nil {
		answers = nil
	}
	targets := p.targets(answers)
	for i, a := range targets {
		dial, end := context.WithTimeout(ctx, time.Until(deadline)/time.Duration(len(targets)-i))
		remote, err := stack.DialContextTCPAddrPort(dial, netip.AddrPortFrom(a, 443))
		end()
		if err != nil {
			continue
		}
		defer remote.Close()
		cancel()
		c.SetDeadline(time.Now().Add(time.Second))
		if _, err = c.Write([]byte{0}); err == nil {
			c.SetDeadline(time.Time{})
			relay(c, remote, idleTime)
		}
		return
	}
	if !time.Now().Before(deadline) && heard.Load() == before {
		status("server not answering")
	}
}

type stream interface {
	net.Conn
	CloseWrite() error
}

type writer func([]byte) (int, error)

func (w writer) Write(b []byte) (int, error) { return w(b) }

func relay(a *net.UnixConn, b stream, idle time.Duration) {
	expire := func() {
		for _, c := range []stream{a, b} {
			c.SetDeadline(time.Now()) // Wake a blocked call.
			c.Close()
		}
	}
	timer := time.AfterFunc(idle, expire)
	defer timer.Stop()
	copyTo := func(dst, src stream) {
		_, err := io.Copy(writer(func(buf []byte) (sent int, err error) {
			bounded()
			timer.Reset(idle)
			if dst == a { // A client may read as slowly as it likes. Its hangup ends this write.
				return a.Write(buf)
			}
			// A stalled upload cannot see its client leave. Look between short waits.
			for start := time.Now(); ; {
				b.SetWriteDeadline(time.Now().Add(goneTime))
				n, err := b.Write(buf[sent:])
				sent += n
				if !os.IsTimeout(err) || time.Since(start) > stallTime || gone(a) {
					return sent, err
				}
			}
		}), src)
		if err != nil || dst.CloseWrite() != nil {
			expire()
		}
	}
	// Once one side has finished, the other has a fixed time. Traffic cannot extend it.
	ended := make(chan time.Duration, 2)
	go func() { copyTo(a, b); ended <- stallTime }()
	go func() { copyTo(b, a); ended <- goneTime }()
	defer time.AfterFunc(<-ended, expire).Stop()
	<-ended
}

// A half-closed client still has a peer name. One that has gone does not.
func gone(c *net.UnixConn) bool {
	raw, err := c.SyscallConn()
	if err == nil {
		raw.Control(func(fd uintptr) { _, err = unix.Getpeername(int(fd)) })
	}
	return err != nil
}
