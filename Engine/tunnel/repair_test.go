package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"syscall"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

// Keep the admission barrier ahead of all traffic. A serialised "32" would
// conceal both admission failures and the space required for live TCP queues.
func fixture(t *testing.T, g *gate) *child {
	t.Helper()
	cfg, keys := config()
	a, b := pair(unix.SOCK_STREAM)
	if g.sandbox {
		var udp int
		var port string
		g.Conn, udp, port = loopback(t)
		g.serve(t, keys)
		path, err := os.Executable()
		check(t, err)
		cmd := underProfile(t, path, "sandbox-wire")
		cmd.ExtraFiles = []*os.File{b, os.NewFile(uintptr(udp), "udp")}
		e := launch(t, cmd, a, bytes.Replace(cfg, []byte("51820"), []byte(port), 1))
		e.word(t, "ready")
		return e
	}
	c, d := pair(unix.SOCK_DGRAM)
	var err error
	g.Conn, err = net.FileConn(c)
	c.Close()
	check(t, err)
	g.serve(t, keys)
	e := launch(t, localChild(b, d), a, cfg)
	e.word(t, "ready")
	return e
}

func connect(t *testing.T, e *child) net.Conn {
	t.Helper()
	c := e.stream(t, header("only.test"))
	t.Cleanup(func() { c.Close() })
	var ack [1]byte
	_, err := io.ReadFull(c, ack[:])
	check(t, err)
	if ack[0] != 0 {
		t.Fatal("bad ack")
	}
	check(t, c.SetDeadline(time.Now().Add(45*time.Second)))
	return c
}

func endLoad(t *testing.T, e *child) int64 {
	t.Helper()
	e.control.Close()
	e.word(t, "stopped")
	e.finish(t)
	return e.cmd.ProcessState.SysUsage().(*syscall.Rusage).Maxrss / 1024
}

type slowReader struct{ io.Reader }

func (s slowReader) Read(p []byte) (int, error) {
	time.Sleep(2 * time.Millisecond)
	return s.Reader.Read(p)
}

func transfer(t *testing.T, direction string, count, mib int, pause time.Duration) {
	move(t, direction, count, mib, pause, false)
}

func move(t *testing.T, direction string, count, mib int, pause time.Duration, sandbox bool) {
	start := time.Now()
	data := make([]byte, mib<<20)
	for i := range data {
		data[i] = byte(i*37 + i/65536)
	}
	ready := make(chan struct{})
	defer func() {
		select {
		case <-ready:
		default:
			close(ready)
		}
	}()
	handler := func(c net.Conn) {
		defer c.Close()
		c.SetDeadline(time.Now().Add(45 * time.Second))
		<-ready
		if direction == "duplex" {
			io.Copy(c, c)
		} else if direction == "up" {
			time.Sleep(pause)
			if verify(c, data) == nil {
				c.Write([]byte{77})
			}
		} else {
			c.Write(data)
		}
	}
	e := fixture(t, &gate{handle: handler, sandbox: sandbox})
	clients := make([]net.Conn, count)
	for i := range clients {
		clients[i] = connect(t, e)
	}
	if count == maxStreams {
		rejected(t, e.stream(t, header("only.test")))
	}
	results := make(chan error, count)
	for _, c := range clients {
		go func() {
			<-ready
			if direction == "duplex" {
				wrote := make(chan error, 1)
				go func() { _, err := c.Write(data); wrote <- err }()
				err := verify(c, data)
				if err != nil {
					c.Close()
				}
				if w := <-wrote; err == nil {
					err = w
				}
				results <- err
				return
			}
			if direction == "up" {
				_, err := c.Write(data)
				if err == nil {
					err = verify(c, []byte{77})
				}
				results <- err
				return
			}
			var src io.Reader = c
			if direction == "slow" {
				src = slowReader{c}
			}
			results <- verify(src, data)
		}()
	}
	close(ready)
	var first error
	done := 0
	for range clients {
		if err := <-results; err == nil {
			done++
		} else if first == nil {
			first = err
		}
	}
	for _, c := range clients {
		c.Close()
	}
	peak := endLoad(t, e)
	t.Logf("%s %d/%d x %d MiB in %v, peak %d KiB", direction, done, count, mib, time.Since(start), peak)
	check(t, first)
	if peak >= maxMemory/1024 {
		t.Fatal("ordinary traffic reached the cut-off")
	}
}

func verify(r io.Reader, data []byte) error {
	var buf [32 << 10]byte
	for len(data) > 0 {
		p := buf[:min(len(data), len(buf))]
		if _, err := io.ReadFull(r, p); err != nil {
			return err
		}
		if !bytes.Equal(p, data[:len(p)]) {
			return fmt.Errorf("incorrect payload")
		}
		data = data[len(p):]
	}
	return nil
}

func TestLoads(t *testing.T) {
	for _, v := range []struct {
		dir     string
		n, size int
	}{
		{"up", 8, 1}, {"up", 16, 1}, {"up", 32, 1},
		{"up", 8, 4}, {"up", 16, 4}, {"up", 32, 4},
		{"down", 8, 8}, {"down", 16, 8}, {"down", 32, 8}, {"slow", 32, 4},
	} {
		t.Run(fmt.Sprintf("%s-%dx%d", v.dir, v.n, v.size), func(t *testing.T) { transfer(t, v.dir, v.n, v.size, 0) })
	}
}

// The same loads over real UDP on loopback, inside the shipped profile.
func TestSandboxLoads(t *testing.T) {
	if os.Getenv("SANDBOX_TEST") != "1" {
		t.Skip("requires sandbox-exec and loopback permission")
	}
	for _, dir := range []string{"up", "down", "slow", "duplex"} {
		t.Run(dir, func(t *testing.T) { move(t, dir, maxStreams, 4, 0, true) })
	}
}

func TestUploadPause(t *testing.T) { t.Parallel(); transfer(t, "up", 1, 6, 6*time.Second) }
func TestDuplex(t *testing.T)      { transfer(t, "duplex", 32, 2, 0) }
func TestLargeUpload(t *testing.T) { transfer(t, "up", 1, 16, 0) }

// Fill every buffer of every place, both ways, and hold them there.
// Then let a client that paused for longer than stallTime read its whole reply.
func TestEverythingFull(t *testing.T) {
	t.Parallel()
	data := make([]byte, 4<<20)
	e := fixture(t, &gate{handle: func(c net.Conn) {
		defer c.Close()
		c.Write(data)
	}})
	var held []net.Conn
	for range maxStreams {
		c := connect(t, e)
		held = append(held, c)
	}
	for _, c := range held[1:] { // The first client only reads.
		go c.Write(data)
	}
	time.Sleep(stallTime + 3*time.Second)
	check(t, held[0].SetDeadline(time.Now().Add(20*time.Second)))
	check(t, verify(held[0], data))
	for _, c := range held {
		c.Close()
	}
	t.Logf("peak %d KiB", endLoad(t, e))
}

// The site closes first, so finished connections linger in the engine's stack.
func TestChurn(t *testing.T) {
	t.Parallel()
	data := make([]byte, 16<<10)
	e := fixture(t, &gate{handle: func(c net.Conn) {
		defer c.Close()
		c.Write(data)
	}})
	start := time.Now()
	const each = 500
	errs := make(chan error, 8)
	for range cap(errs) {
		go func() {
			for range each {
				c := e.stream(t, header("only.test"))
				err := verify(c, append([]byte{0}, data...))
				c.Close()
				if err != nil {
					errs <- err
					return
				}
			}
			errs <- nil
		}()
	}
	for range cap(errs) {
		check(t, <-errs)
	}
	t.Logf("%d short connections in %v, peak %d KiB", cap(errs)*each, time.Since(start), endLoad(t, e))
}

// A client that has only finished sending is still there. Its upload may stall.
func TestHalfClosedUpload(t *testing.T) {
	t.Parallel()
	a, b := pair(unix.SOCK_STREAM)
	c, d := pair(unix.SOCK_STREAM)
	client, engine, remote, site := testStream(t, a), testStream(t, b), testStream(t, c), testStream(t, d)
	defer client.Close()
	defer site.Close()
	go func() { relay(engine, remote, idleTime); engine.Close(); remote.Close() }()
	data := make([]byte, 20<<10) // More than one socket holds, less than all of them.
	check(t, client.SetWriteDeadline(time.Now().Add(time.Second)))
	_, err := client.Write(data)
	check(t, err)
	check(t, client.CloseWrite())
	time.Sleep(9 * time.Second)
	check(t, site.SetReadDeadline(time.Now().Add(2*time.Second)))
	got, err := io.ReadAll(site)
	check(t, err)
	if len(got) != len(data) {
		t.Fatalf("site got %d of %d bytes", len(got), len(data))
	}
}

func TestDeadSite(t *testing.T) {
	t.Parallel()
	g := new(gate)
	e := fixture(t, g)
	c := connect(t, e)
	g.mode.Store(8)
	start := time.Now()
	var pending []net.Conn
	for range 3 {
		pending = append(pending, e.stream(t, header("api.example.test")))
	}
	for i := range 8 {
		time.Sleep(time.Second)
		_, err := c.Write([]byte{byte(i)})
		check(t, err)
		check(t, verify(c, []byte{byte(i)}))
	}
	for _, failed := range pending {
		rejected(t, failed)
	}
	if time.Since(start) < 8*time.Second {
		t.Fatal("destination did not time out")
	}
	t.Logf("three timeouts, eight echoes in %v", time.Since(start))
	_, err := c.Write([]byte{9})
	check(t, err)
	check(t, verify(c, []byte{9}))
	endLoad(t, e) // stopped must be the next word
}

// Run a permanent stall alongside the FIN test so the waits overlap.
func stall(t *testing.T) <-chan time.Duration {
	a, b := pair(unix.SOCK_STREAM)
	c, d := pair(unix.SOCK_STREAM)
	client, engine, remote, site := testStream(t, a), testStream(t, b), testStream(t, c), testStream(t, d)
	t.Cleanup(func() { client.Close(); engine.Close(); remote.Close(); site.Close() })
	done := make(chan time.Duration, 1)
	start := time.Now()
	go func() { relay(engine, remote, idleTime); done <- time.Since(start) }()
	check(t, client.SetWriteDeadline(time.Now().Add(150*time.Millisecond)))
	if n, err := client.Write(make([]byte, 2<<20)); n == 0 || !os.IsTimeout(err) {
		t.Fatal("not stalled")
	}
	return done
}

func TestSiteEOF(t *testing.T) {
	t.Parallel()
	stalled := stall(t)
	e := fixture(t, &gate{handle: func(c net.Conn) {
		defer c.Close()
		c.(stream).CloseWrite()
		io.Copy(io.Discard, c)
	}})
	var held []net.Conn
	for range maxStreams {
		c := connect(t, e)
		if _, err := c.Read(make([]byte, 1)); err != io.EOF {
			t.Fatalf("site EOF: %v", err)
		}
		held = append(held, c)
	}
	start := time.Now()
	rejected(t, e.stream(t, header("only.test")))
	// Continue writing after FIN. Traffic cannot keep extending the grace.
	for time.Since(start) < 29*time.Second {
		for _, c := range held {
			_, err := c.Write([]byte{7})
			check(t, err)
		}
		time.Sleep(time.Second)
	}
	time.Sleep(2 * time.Second)
	for range maxStreams {
		connect(t, e)
	}
	select {
	case d := <-stalled:
		if d < stallTime || d > stallTime+2*goneTime {
			t.Errorf("stalled upload ended after %v", d)
		}
	case <-time.After(2 * goneTime):
		t.Error("stalled upload still held")
	}
	t.Logf("all places reused after %v", time.Since(start))
	endLoad(t, e)
}

func TestLostPeer(t *testing.T) {
	t.Parallel()
	g := new(gate)
	g.drop.Store(true)
	e := fixture(t, g)
	start := time.Now()
	rejected(t, e.stream(t, header("only.test")))
	e.word(t, "server not answering")
	t.Logf("no answer after %v", time.Since(start))
	e.word(t, "stopped")
	e.finish(t)
	if d := time.Since(start); d < 14*time.Second || d > 18*time.Second {
		t.Fatalf("unexpected stop at %v", d)
	}
	t.Logf("stopped after %v", time.Since(start))
}

// An established peer may be lost without another call to open.
func TestLostDuringStream(t *testing.T) {
	t.Parallel()
	g := new(gate)
	e := fixture(t, g)
	c := connect(t, e)
	g.drop.Store(true)
	start := time.Now()
	_, err := c.Write([]byte{42})
	check(t, err)
	check(t, c.SetReadDeadline(start.Add(35*time.Second)))
	if _, err = c.Read(make([]byte, 1)); err == nil || os.IsTimeout(err) {
		t.Fatalf("silent tunnel not stopped: %v", err)
	}
	e.word(t, "stopped")
	e.finish(t)
	if d := time.Since(start); d < 29*time.Second || d > 34*time.Second {
		t.Fatalf("unexpected stop at %v", d)
	}
	t.Logf("established tunnel stopped after %v", time.Since(start))
}

// Exercise Darwin's actual queue error without teaching the socket to retry.
func TestDatagramQueue(t *testing.T) {
	a, b := pair(unix.SOCK_DGRAM)
	defer a.Close()
	defer b.Close()
	check(t, unix.SetsockoptInt(int(b.Fd()), unix.SOL_SOCKET, unix.SO_RCVBUF, 4096))
	socket, err := net.FileConn(a)
	check(t, err)
	defer socket.Close()
	check(t, socket.SetWriteDeadline(time.Now().Add(time.Second)))
	data := make([]byte, 1280)
	n := 0
	for n < 10 {
		_, err = socket.Write(data)
		if err != nil {
			break
		}
		n++
	}
	if !errors.Is(err, unix.ENOBUFS) || n == 0 {
		t.Fatalf("queue did not fill: %d, %v", n, err)
	}
	w := wire{socket: socket}
	for range 8 {
		check(t, w.Send([][]byte{data}, &w.peer))
	}
	for range n {
		_, err = b.Read(data)
		check(t, err)
	}
	data[0] = 42
	check(t, w.Send([][]byte{data}, &w.peer))
	reader, err := net.FileConn(b)
	check(t, err)
	defer reader.Close()
	check(t, reader.SetReadDeadline(time.Now().Add(time.Second)))
	check(t, verify(reader, data))
}

func TestReturnsAfterWarning(t *testing.T) {
	t.Parallel()
	g := new(gate)
	g.drop.Store(true)
	e := fixture(t, g)
	start := time.Now()
	rejected(t, e.stream(t, header("only.test")))
	e.word(t, "server not answering")
	g.drop.Store(false)
	c := connect(t, e)
	// Stay quiet beyond the first handshake's expiry.
	time.Sleep(time.Until(start.Add(16 * time.Second)))
	_, err := c.Write([]byte{15})
	check(t, err)
	check(t, verify(c, []byte{15}))
	endLoad(t, e)
}
