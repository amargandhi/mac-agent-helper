package main

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"golang.org/x/crypto/curve25519"
	"golang.org/x/net/dns/dnsmessage"
	"golang.org/x/sys/unix"
	"golang.zx2c4.com/wireguard/conn"
)

// Only the test executable can replace outer UDP with an anonymous datagram
// pair. This still runs both WireGuard devices, netstacks and the actual IPC.
func TestMain(m *testing.M) {
	if len(os.Args) == 2 && os.Args[1] == "sandbox-probe" {
		probeSandbox()
		os.Exit(0)
	}
	if len(os.Args) == 2 && os.Args[1] == "sandbox-wire" {
		os.Args = os.Args[:1]
		c, ok := take(4).(*net.UDPConn)
		if !ok || !secure() || !c.RemoteAddr().(*net.UDPAddr).IP.IsLoopback() {
			os.Exit(2)
		}
		port := c.RemoteAddr().(*net.UDPAddr).AddrPort().Port()
		if !run(c, netip.AddrPortFrom(netip.MustParseAddr("1.2.3.4"), port)) {
			os.Exit(2)
		}
		os.Exit(0)
	}
	switch os.Args[0] {
	case "release", "retain":
		memoryProbe(os.Args[0] == "retain")
		os.Exit(0)
	case "no-address", "unanswered":
		failSends(os.Args[0])
		os.Exit(2)
	case "rss":
		var r unix.Rusage
		if unix.Getrusage(unix.RUSAGE_SELF, &r) != nil || r.Maxrss < 1024*1024 {
			os.Exit(2)
		}
		os.Exit(0)
	case "local-wire":
		if !secure() || runtime.GOMAXPROCS(0) != 2 || !run(take(4), netip.MustParseAddrPort("1.2.3.4:51820")) {
			status("refused settings")
		}
		os.Exit(0)
	case "other-peer":
		a, b := pair(unix.SOCK_STREAM)
		if pass(3, b) != nil {
			os.Exit(2)
		}
		a.Close()
		os.Exit(0)
	case "doomed-parent":
		a, b := pair(unix.SOCK_STREAM)
		c, d := pair(unix.SOCK_DGRAM)
		cmd := localChild(b, d)
		cmd.Stdin, cmd.Stdout = os.Stdin, os.Stdout
		if cmd.Start() != nil {
			os.Exit(2)
		}
		b.Close()
		d.Close()
		if pass(3, a) != nil {
			os.Exit(3)
		} // grandparent holds the control writer
		defer c.Close()
		cmd.Wait()
		os.Exit(0)
	}
	bounded = func() {} // The test runner hosts the peer and all client buffers.
	stop = func() {}    // Its peers outlive the engines they talk to.
	os.Exit(m.Run())
}

func pair(typ int) (*os.File, *os.File) {
	f, e := unix.Socketpair(unix.AF_UNIX, typ, 0)
	if e != nil {
		panic(e)
	}
	if typ == unix.SOCK_DGRAM {
		for _, fd := range f {
			if err := unix.SetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_RCVBUF, 1<<20); err != nil {
				panic(err)
			}
		}
	}
	unix.CloseOnExec(f[0])
	unix.CloseOnExec(f[1])
	return os.NewFile(uintptr(f[0]), "left"), os.NewFile(uintptr(f[1]), "right")
}
func pass(control int, stream *os.File) error {
	defer stream.Close()
	return unix.Sendmsg(control, []byte{1}, unix.UnixRights(int(stream.Fd())), nil, 0)
}
func self(arg string) *exec.Cmd {
	path, e := os.Executable()
	if e != nil {
		panic(e)
	}
	cmd := exec.Command(path)
	cmd.Args = []string{arg}
	cmd.Env = []string{}
	return cmd
}
func localChild(control, outer *os.File) *exec.Cmd {
	cmd := self("local-wire")
	cmd.ExtraFiles = []*os.File{control, outer}
	return cmd
}
func check(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
func keypair() ([]byte, []byte) {
	sk := make([]byte, 32)
	rand.Read(sk)
	pk, _ := curve25519.X25519(sk, curve25519.Basepoint)
	return sk, pk
}
func config() ([]byte, []byte) {
	a, x := keypair()
	b, y := keypair()
	return append(append(a, y...), fields...), append(b, x...)
}

type child struct {
	control *os.File
	cmd     *exec.Cmd
	out     *os.File
	stderr  bytes.Buffer
}

func launch(t *testing.T, cmd *exec.Cmd, control *os.File, cfg []byte) *child {
	t.Helper()
	e := &child{control: control, cmd: cmd}
	r, w, err := os.Pipe()
	check(t, err)
	e.out = r
	cmd.Stdin, cmd.Stdout, cmd.Stderr = bytes.NewReader(cfg), w, &e.stderr
	check(t, cmd.Start())
	w.Close()
	for _, f := range cmd.ExtraFiles {
		f.Close()
	}
	t.Cleanup(func() {
		control.Close()
		r.Close()
		if cmd.ProcessState == nil {
			cmd.Process.Kill()
			cmd.Wait()
		}
	})
	return e
}
func (e *child) word(t *testing.T, want string) {
	t.Helper()
	check(t, e.out.SetReadDeadline(time.Now().Add(8*time.Second)))
	b := make([]byte, len(want)+1)
	if _, err := io.ReadFull(e.out, b); err != nil || string(b) != want+"\n" {
		t.Fatalf("expected %s, status missing or invalid (%v)", want, err)
	}
}
func (e *child) finish(t *testing.T) {
	t.Helper()
	e.control.Close()
	check(t, e.out.SetReadDeadline(time.Now().Add(3*time.Second)))
	rest, err := io.ReadAll(e.out)
	check(t, err)
	check(t, e.cmd.Wait())
	if len(rest) != 0 || e.stderr.Len() != 0 {
		t.Error("unexpected output")
	}
}

type handed struct {
	*net.UnixConn
	f *os.File
}

func (h *handed) Read(b []byte) (int, error) {
	n, err := h.UnixConn.Read(b)
	h.f.Close()
	return n, err
}
func (e *child) stream(t *testing.T, req []byte) net.Conn {
	t.Helper()
	a, b := pair(unix.SOCK_STREAM)
	defer a.Close()
	c, err := net.FileConn(a)
	check(t, err)
	check(t, c.SetDeadline(time.Now().Add(12*time.Second)))
	if req != nil {
		_, err = c.Write(req)
		check(t, err)
	}
	check(t, unix.Sendmsg(int(e.control.Fd()), []byte{1}, unix.UnixRights(int(b.Fd())), nil, 0))
	return &handed{c.(*net.UnixConn), b}
}

func TestStartup(t *testing.T) {
	valid, _ := config()
	for _, name := range []string{"empty", "short", "short psk", "bad psk frame", "oversize", "malformed", "wrong peer", "zero secret", "zero public", "low order", "self", "arg", "env", "wrong control", "wrong udp"} {
		t.Run(name, func(t *testing.T) {
			a, b := pair(unix.SOCK_STREAM)
			c, d := pair(unix.SOCK_DGRAM)
			defer c.Close()
			cmd := localChild(b, d)
			cfg := bytes.Clone(valid)
			switch name {
			case "empty":
				cfg = nil
			case "short":
				cfg = cfg[:64]
			case "short psk":
				cfg = append(cfg[:64], make([]byte, 32)...)
			case "bad psk frame":
				cfg = append(append(cfg[:64], make([]byte, 33)...), fields...)
			case "oversize":
				cfg = append(cfg, make([]byte, maxSettings)...)
			case "malformed":
				cfg = append(cfg, '\n')
			case "wrong peer":
				cfg = bytes.Replace(cfg, []byte("51820"), []byte("51821"), 1)
			case "zero secret":
				clear(cfg[:32])
			case "zero public":
				clear(cfg[32:64])
			case "low order":
				clear(cfg[32:64])
				cfg[32] = 1
			case "self":
				pk, _ := curve25519.X25519(cfg[:32], curve25519.Basepoint)
				copy(cfg[32:], pk)
			case "arg":
				cmd.Args = append(cmd.Args, "test")
			case "env":
				cmd.Env = []string{"UNEXPECTED=1"}
			case "wrong control":
				cmd.ExtraFiles = []*os.File{d, b}
			case "wrong udp":
				if os.Getenv("ENGINE") == "" {
					a.Close()
					b.Close()
					d.Close()
					t.Skip("build.sh sets ENGINE")
				}
				cmd = exec.Command(os.Getenv("ENGINE"))
				cmd.Env = []string{}
				cmd.ExtraFiles = []*os.File{b, d}
			}
			e := launch(t, cmd, a, cfg)
			e.word(t, "refused settings")
			e.finish(t)
		})
	}
}
func TestParentKilled(t *testing.T) {
	cfg, _ := config()
	cmd := self("doomed-parent")
	handoff, childEnd := pair(unix.SOCK_STREAM)
	defer handoff.Close()
	defer childEnd.Close()
	cmd.ExtraFiles = []*os.File{childEnd}
	r, w, err := os.Pipe()
	check(t, err)
	defer r.Close()
	cmd.Stdin, cmd.Stdout = bytes.NewReader(cfg), w
	check(t, cmd.Start())
	w.Close()
	defer cmd.Process.Kill()
	e := &child{out: r}
	e.word(t, "ready")
	var tag [1]byte
	oob := make([]byte, unix.CmsgSpace(4))
	_, _, _, _, err = unix.Recvmsg(int(handoff.Fd()), tag[:], oob, 0)
	check(t, err)
	msgs, err := unix.ParseSocketControlMessage(oob)
	check(t, err)
	fds, err := unix.ParseUnixRights(&msgs[0])
	check(t, err)
	defer unix.Close(fds[0])
	check(t, cmd.Process.Kill())
	cmd.Wait()
	check(t, r.SetReadDeadline(time.Now().Add(3*time.Second)))
	got, err := io.ReadAll(r)
	check(t, err)
	if string(got) != "stopped\n" {
		t.Error("missing shutdown and EOF")
	}
}
func TestControl(t *testing.T) {
	for _, bad := range []string{"missing", "multiple", "wrong type", "wrong PID", "tag"} {
		t.Run(bad, func(t *testing.T) {
			cfg, _ := config()
			a, b := pair(unix.SOCK_STREAM)
			c, d := pair(unix.SOCK_DGRAM)
			defer c.Close()
			e := launch(t, localChild(b, d), a, cfg)
			e.word(t, "ready")
			switch bad {
			case "wrong PID":
				cmd := self("other-peer")
				cmd.ExtraFiles = []*os.File{a}
				check(t, cmd.Run())
			case "wrong type":
				check(t, pass(int(a.Fd()), c))
			case "multiple":
				check(t, unix.Sendmsg(int(a.Fd()), []byte{1}, unix.UnixRights(int(c.Fd()), int(c.Fd())), nil, 0))
			case "tag":
				_, err := a.Write([]byte{2})
				check(t, err)
			case "missing":
				_, err := a.Write([]byte{1})
				check(t, err)
			}
			if bad == "wrong PID" || bad == "wrong type" {
				rejected(t, e.stream(t, []byte{0}))
				e.control.Close()
			}
			e.word(t, "stopped")
			e.finish(t)
		})
	}
}

type gate struct {
	net.Conn
	drop    atomic.Bool
	mode    atomic.Int32
	queries atomic.Int32
	hold    chan struct{}
	handle  func(net.Conn)
	sandbox bool
}

func (g *gate) Write(b []byte) (int, error) {
	if g.drop.Load() {
		return len(b), nil
	}
	// The test server outlives each engine. Model loss after it exits.
	if n, err := g.Conn.Write(b); err == nil {
		return n, nil
	}
	return len(b), nil
}
func (g *gate) serve(t *testing.T, keys []byte) {
	dns := netip.MustParseAddr("10.0.0.53")
	dest := netip.MustParseAddr("93.184.216.34")
	p := &policy{server: netip.MustParseAddrPort("127.0.0.1:51821"), local: []netip.Addr{dns, dest}, mtu: 1280}
	stack := p.start(g, keys)
	if stack == nil || !bytes.Equal(keys, make([]byte, len(keys))) {
		t.Fatal("server startup or key clearing")
	}
	ns, err := stack.ListenUDPAddrPort(netip.AddrPortFrom(dns, 53))
	check(t, err)
	t.Cleanup(func() { ns.Close(); g.Close() })
	go func() {
		var b [512]byte
		for {
			n, from, err := ns.ReadFrom(b[:])
			if err != nil {
				return
			}
			var q dnsmessage.Message
			if q.Unpack(b[:n]) != nil || len(q.Questions) != 1 {
				continue
			}
			g.queries.Add(1)
			q.Response, q.RecursionAvailable = true, true
			name := q.Questions[0].Name
			addrs := []netip.Addr{dest}
			switch g.mode.Load() {
			case 1:
				addrs = []netip.Addr{netip.MustParseAddr("127.0.0.1")}
			case 2:
				addrs = append(addrs, netip.MustParseAddr("169.254.169.254"))
			case 3:
				addrs = nil
			case 8:
				addrs = []netip.Addr{netip.MustParseAddr("93.184.216.35")}
			case 5:
				addrs = append([]netip.Addr{netip.MustParseAddr("93.184.216.35")}, addrs...)
			case 6:
				g.mode.Store(7)
				continue
			case 7:
				// The old six-second deadline left only a second for this reply.
				time.Sleep(1300 * time.Millisecond)
			case 4:
				addrs = append(addrs, netip.MustParseAddr("2606:4700:4700::1111"))
			}
			for _, a := range addrs {
				var body dnsmessage.ResourceBody
				if a.Is4() {
					body = &dnsmessage.AResource{A: a.As4()}
				} else {
					body = &dnsmessage.AAAAResource{AAAA: a.As16()}
				}
				q.Answers = append(q.Answers, dnsmessage.Resource{Header: dnsmessage.ResourceHeader{Name: name, Class: dnsmessage.ClassINET}, Body: body})
			}
			out, _ := q.Pack()
			ns.WriteTo(out, from)
		}
	}()
	l, err := stack.ListenTCPAddrPort(netip.AddrPortFrom(dest, 443))
	check(t, err)
	t.Cleanup(func() { l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			if g.handle != nil {
				go g.handle(c)
				continue
			}
			if g.hold != nil {
				go func() { <-g.hold; c.Close() }()
				continue
			}
			go func() { defer c.Close(); io.Copy(c, c) }()
		}
	}()
}
func rejected(t *testing.T, c net.Conn) {
	t.Helper()
	defer c.Close()
	var b [1]byte
	n, err := c.Read(b[:])
	if n != 0 || err == nil || os.IsTimeout(err) {
		t.Fatal("not promptly refused")
	}
}
func echo(t *testing.T, c net.Conn) {
	t.Helper()
	buf := []byte{22, 3, 3, 0, 5, 1, 0, 0, 1, 0}
	_, err := c.Write(buf)
	check(t, err)
	reply := make([]byte, len(buf)+1)
	_, err = io.ReadFull(c, reply)
	check(t, err)
	if reply[0] != 0 || !bytes.Equal(reply[1:], buf) {
		t.Fatal("echo mismatch")
	}
}

func complete(t *testing.T, c net.Conn) {
	t.Helper()
	check(t, c.(*handed).CloseWrite())
	_, err := io.ReadAll(c)
	check(t, err)
	c.Close()
}

func TestWireGuard(t *testing.T)    { exercise(t, false, false) }
func TestPresharedKey(t *testing.T) { exercise(t, false, true) }
func TestSandbox(t *testing.T) {
	if os.Getenv("SANDBOX_TEST") != "1" {
		t.Skip("requires sandbox-exec and loopback permission")
	}
	exercise(t, true, true)
}

// Both UDP sockets are bound to loopback and connected before launch.
func loopback(t *testing.T) (net.Conn, int, string) {
	var f [2]int
	var addrs [2]unix.Sockaddr
	for i := range f {
		fd, err := unix.Socket(unix.AF_INET, unix.SOCK_DGRAM, 0)
		check(t, err)
		f[i] = fd
		unix.CloseOnExec(fd)
		check(t, unix.Bind(fd, &unix.SockaddrInet4{Addr: [4]byte{127, 0, 0, 1}}))
		addrs[i], err = unix.Getsockname(fd)
		check(t, err)
	}
	check(t, unix.Connect(f[0], addrs[1]))
	check(t, unix.Connect(f[1], addrs[0]))
	return take(f[0]), f[1], strconv.Itoa(addrs[0].(*unix.SockaddrInet4).Port)
}

func exercise(t *testing.T, sandbox, shared bool) {
	cfg, keys := config()
	if shared {
		var frame [34]byte
		rand.Read(frame[1:33])
		cfg = append(append(cfg[:64], frame[:]...), fields...)
		keys = append(keys, frame[:]...)
		// Two peers ignoring the key would still interoperate. Check the UAPI line too.
		config := (&policy{}).peerConfig(keys)
		if !bytes.Contains(config, []byte("\npreshared_key="+hex.EncodeToString(frame[1:33])+"\n")) {
			t.Fatal("missing preshared key in peer configuration")
		}
	}
	a, b := pair(unix.SOCK_STREAM)
	var server net.Conn
	var cmd *exec.Cmd
	if sandbox {
		var f1 int
		var port string
		server, f1, port = loopback(t)
		cfg = bytes.Replace(cfg, []byte("51820"), []byte(port), 1)
		// No loopback exception in the release binary. Check its refusal
		// with the same sandbox, pipes and connected UDP descriptor first.
		rx, tx := pair(unix.SOCK_STREAM)
		dup, err := unix.Dup(f1)
		check(t, err)
		prod := underProfile(t, os.Getenv("ENGINE"))
		prod.ExtraFiles = []*os.File{tx, os.NewFile(uintptr(dup), "udp")}
		refusal := launch(t, prod, rx, bytes.Replace(cfg, []byte("1.2.3.4:"), []byte("127.0.0.1:"), 1))
		refusal.word(t, "refused settings")
		refusal.finish(t)
		path, err := os.Executable()
		check(t, err)
		cmd = underProfile(t, path, "sandbox-wire")
		cmd.ExtraFiles = []*os.File{b, os.NewFile(uintptr(f1), "udp")}
	} else {
		c, d := pair(unix.SOCK_DGRAM)
		var err error
		server, err = net.FileConn(c)
		check(t, err)
		c.Close()
		cmd = localChild(b, d)
	}
	g := &gate{Conn: server}
	g.serve(t, keys)
	e := launch(t, cmd, a, cfg)
	e.word(t, "ready")
	request := header("api.example.test")
	c := e.stream(t, request)
	echo(t, c)
	check(t, c.SetDeadline(time.Now().Add(25*time.Second)))
	if !sandbox && os.Getenv("QUIET_TEST") == "1" {
		check(t, c.SetDeadline(time.Now().Add(4*time.Minute)))
		time.Sleep(3 * time.Minute)
		_, err := c.Write([]byte{41})
		check(t, err)
		var b [1]byte
		_, err = io.ReadFull(c, b[:])
		check(t, err)
		if b[0] != 41 {
			t.Fatal("lost quiet stream")
		}
		t.Log("echo after 3 minutes of silence")
	}
	inspect(t, e, cfg[:len(keys)], sandbox)
	left, right := pair(unix.SOCK_STREAM)
	left.Close()
	check(t, pass(int(a.Fd()), right))
	for _, mode := range []int32{5, 6} {
		g.mode.Store(mode)
		start := time.Now()
		another := e.stream(t, request)
		echo(t, another)
		complete(t, another)
		t.Logf("recovery mode %d after %v", mode, time.Since(start))
	}
	g.mode.Store(0)
	_, err := c.Write([]byte{42})
	check(t, err)
	var reply [1]byte
	_, err = io.ReadFull(c, reply[:])
	check(t, err)
	if reply[0] != 42 {
		t.Fatal("lost existing stream")
	}
	c.Close()
	q := g.queries.Load()
	for _, b := range [][]byte{header("badexample.test"), header("only.test:80"), header("127.0.0.1"), {5, 3, 0, 1, 127, 0, 0, 1, 1, 187}, {255}, {0}, {10, 'a'}} {
		rejected(t, e.stream(t, b))
	}
	if g.queries.Load() != q {
		t.Fatal("DNS before policy")
	}
	for _, mode := range []int32{1, 2, 3, 4} {
		g.mode.Store(mode)
		rejected(t, e.stream(t, request))
	}
	g.mode.Store(0)
	probe := e.stream(t, request)
	echo(t, probe)
	complete(t, probe)
	time.Sleep(100 * time.Millisecond) // Let the last FIN arrive before simulating loss.
	g.drop.Store(true)
	before := g.queries.Load()
	start := time.Now()
	rejected(t, e.stream(t, request))
	t.Logf("drop after %v (%d DNS queries)", time.Since(start), g.queries.Load()-before)
	e.word(t, "server not answering")
	g.drop.Store(false)
	var held []net.Conn
	for range maxStreams {
		c := e.stream(t, request)
		echo(t, c)
		held = append(held, c)
	}
	rejected(t, e.stream(t, request))
	for _, c := range held {
		complete(t, c)
	}
	for range 1000 {
		c := e.stream(t, header("only.test"))
		echo(t, c)
		complete(t, c)
	}
	e.control.Close()
	e.word(t, "stopped")
	e.finish(t)
}

func inspect(t *testing.T, e *child, keys []byte, sandbox bool) {
	pid := strconv.Itoa(e.cmd.Process.Pid)
	checkKeys := func(out []byte) {
		secrets := [][]byte{keys[:32], keys[32:64]}
		if len(keys) > 64 {
			secrets = append(secrets, keys[65:97])
		}
		for _, k := range secrets {
			for _, v := range [][]byte{k, []byte(hex.EncodeToString(k)), []byte(base64.StdEncoding.EncodeToString(k))} {
				if bytes.Contains(out, v) {
					t.Fatal("key in process surface")
				}
			}
		}
	}
	checkKeys([]byte(strings.Join(append(e.cmd.Args, e.cmd.Env...), " ")))
	for _, path := range []string{e.cmd.Path, os.Getenv("ENGINE"), "engine.sb"} {
		if path == "" || path == "/usr/bin/sandbox-exec" {
			continue
		}
		out, err := exec.Command("/usr/bin/strings", "-a", path).Output()
		check(t, err)
		checkKeys(out)
	}
	if !sandbox && os.Getenv("INSPECT_HOLD") == "1" {
		t.Logf("Manual idle inspection of PID %s for 30 seconds", pid)
		time.Sleep(30 * time.Second)
	}
	out, err := exec.Command("/bin/ps", "-p", pid, "-Eww", "-o", "command=").Output()
	if !sandbox && os.IsPermission(err) {
		t.Log("ps unavailable, external process checks require TestSandbox")
		return
	}
	check(t, err)
	checkKeys(out)
	out, err = exec.Command("/usr/sbin/lsof", "-nP", "-a", "-p", pid, "-F", "ftnP").Output()
	check(t, err)
	checkKeys(out)
	var udp, unixSockets int
	scan := bufio.NewScanner(bytes.NewReader(out))
	for scan.Scan() {
		line := scan.Text()
		if line == "tIPv4" || line == "tIPv6" {
			udp++
		}
		if line == "tunix" {
			unixSockets++
		}
		if strings.Contains(line, "LISTEN") || line == "PTCP" {
			t.Error("host listener or TCP")
		}
	}
	want := 0
	if sandbox {
		want = 1
	}
	if udp != want || unixSockets < 2 || sandbox && (!bytes.Contains(out, []byte("->127.0.0.1:")) || !bytes.Contains(out, []byte("PUDP"))) {
		t.Fatalf("unexpected lsof Internet=%d Unix=%d", udp, unixSockets)
	}
	t.Logf("lsof Internet=%d Unix=%d", udp, unixSockets)
	for i := range 2 {
		if i > 0 {
			time.Sleep(3 * time.Second)
		}
		out, err = exec.Command("/bin/ps", "-p", pid, "-o", "time=,rss=,%cpu=").Output()
		check(t, err)
		t.Logf("idle +%ds cumulative CPU, RSS KiB, %%CPU: %s", i*3, strings.TrimSpace(string(out)))
	}
}

func TestIdle(t *testing.T) {
	left, right := pair(unix.SOCK_STREAM)
	up, down := pair(unix.SOCK_STREAM)
	defer left.Close()
	defer down.Close()
	c, err := net.FileConn(right)
	check(t, err)
	right.Close()
	defer c.Close()
	d, err := net.FileConn(up)
	check(t, err)
	up.Close()
	defer d.Close()
	done := make(chan struct{})
	go func() { relay(c.(*net.UnixConn), d.(*net.UnixConn), 150*time.Millisecond); close(done) }()
	select {
	case <-done:
		t.Fatal("premature close")
	case <-time.After(50 * time.Millisecond):
	}
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("idle not closed")
	}
}

func TestRejectNonPipes(t *testing.T) {
	a, b := pair(unix.SOCK_STREAM)
	c, d := pair(unix.SOCK_DGRAM)
	defer a.Close()
	defer b.Close()
	defer c.Close()
	defer d.Close()
	x, y := pair(unix.SOCK_STREAM)
	defer x.Close()
	defer y.Close()
	cmd := localChild(b, d)
	cmd.Stdin = x
	out, err := cmd.Output()
	check(t, err)
	if string(out) != "refused settings\n" {
		t.Error("accepted socket as config")
	}
	cmd = localChild(b, d)
	cmd.Stdout = x
	if err := cmd.Run(); err == nil {
		t.Error("accepted socket as status")
	}
}

func underProfile(t *testing.T, path string, args ...string) *exec.Cmd {
	t.Helper()
	profile, err := os.ReadFile("engine.sb")
	check(t, err)
	cmd := exec.Command("/usr/bin/sandbox-exec", append([]string{"-D", "ENGINE=" + path, "-p", string(profile), path}, args...)...)
	cmd.Env = []string{}
	return cmd
}

// Only inspect this project's own files. O_WRONLY without O_TRUNC never changes them.
func probeSandbox() {
	if m := held(); m < 1<<20 || m >= maxMemory {
		os.Exit(3)
	}
	denied := func(err error) {
		if err == nil || !os.IsPermission(err) {
			os.Exit(3)
		}
	}
	for _, mode := range []int{os.O_RDONLY, os.O_WRONLY} {
		_, err := os.OpenFile("engine.sb", mode, 0)
		denied(err)
	}
	for _, typ := range []int{unix.SOCK_DGRAM, unix.SOCK_STREAM} {
		fd, err := unix.Socket(unix.AF_INET, typ, 0)
		if err == nil {
			err = unix.Bind(fd, &unix.SockaddrInet4{Addr: [4]byte{127, 0, 0, 1}})
			unix.Close(fd)
		}
		denied(err)
	}
	denied(exec.Command(os.Args[0], "-test.run=^$").Run())
}

func TestSandboxDenials(t *testing.T) {
	if os.Getenv("SANDBOX_TEST") != "1" {
		t.Skip("requires applying a sandbox")
	}
	path, err := os.Executable()
	check(t, err)
	check(t, underProfile(t, path, "sandbox-probe").Run())
}

type broken struct {
	net.Conn
	err error
}

func (b *broken) Write(p []byte) (int, error) {
	if b.err != nil {
		return 0, &net.OpError{Op: "write", Err: b.err}
	}
	return len(p), nil
}
func (b *broken) Read(p []byte) (int, error) {
	if b.err != nil {
		return 0, &net.OpError{Op: "read", Err: b.err}
	}
	p[0] = 42
	return 1, nil
}

func failSends(name string) {
	b := new(broken)
	w := &wire{socket: b}
	send := func(kind byte) {
		if w.Send([][]byte{{kind}}, &w.peer) != nil {
			os.Exit(2)
		}
	}
	if name == "no-address" {
		b.err = unix.EADDRNOTAVAIL
		send(4)
		return
	}
	// Any number of failed sends, and three lost handshakes, are survivable.
	for _, b.err = range []error{unix.ENOBUFS, unix.EHOSTDOWN, unix.ENETDOWN, unix.EHOSTUNREACH, unix.EMSGSIZE} {
		for range 10 {
			send(4)
		}
	}
	for range 5 {
		for range 3 {
			send(1)
		}
		b.err = nil // One packet from the server starts the count again.
		w.receive([][]byte{{0}}, []int{0}, []conn.Endpoint{nil})
		b.err = unix.ENETDOWN
	}
	status("ready")
	for range 4 {
		send(1)
	}
}

func TestFailedSends(t *testing.T) {
	for name, want := range map[string]string{"no-address": "stopped\n", "unanswered": "ready\nstopped\n"} {
		got, err := self(name).Output()
		check(t, err)
		if string(got) != want {
			t.Errorf("%s, got %q", name, got)
		}
	}
}

func TestReceiveRecovers(t *testing.T) {
	b := new(broken)
	w := &wire{socket: b}
	buf, sizes, peers := [][]byte{{0}}, []int{0}, []conn.Endpoint{nil}
	for _, e := range []error{unix.EMSGSIZE, unix.EHOSTDOWN, unix.ENETDOWN, unix.ENOBUFS, unix.ECONNREFUSED, unix.EHOSTUNREACH, unix.ENETUNREACH, unix.EADDRNOTAVAIL} {
		b.err = e
		start := time.Now()
		if n, err := w.receive(buf, sizes, peers); err != nil || n != 0 || time.Since(start) < 100*time.Millisecond {
			t.Fatal(e)
		}
		b.err = nil
		if n, err := w.receive(buf, sizes, peers); err != nil || n != 1 || buf[0][0] != 42 || peers[0] != &w.peer {
			t.Fatal("did not recover")
		}
	}
	b.err = net.ErrClosed
	if _, err := w.receive(buf, sizes, peers); !errors.Is(err, net.ErrClosed) {
		t.Fatal("swallowed close")
	}
}

func TestNarrowProfile(t *testing.T) {
	b, err := os.ReadFile("engine.sb")
	check(t, err)
	s := string(b)
	if !strings.Contains(s, "(deny process-info*)") || strings.Contains(s, "file-read*") || strings.Contains(s, "kern.osrelease") || strings.Contains(s, "hw.logicalcpu") || strings.Contains(s, `"hw.pagesize"`) {
		t.Fatal("profile grants too much")
	}
}

func stalled(t *testing.T) *child {
	cfg, keys := config()
	a, b := pair(unix.SOCK_STREAM)
	c, d := pair(unix.SOCK_DGRAM)
	server, err := net.FileConn(c)
	check(t, err)
	c.Close()
	g := &gate{Conn: server, hold: make(chan struct{})}
	g.serve(t, keys)
	t.Cleanup(func() { close(g.hold) })
	e := launch(t, localChild(b, d), a, cfg)
	e.word(t, "ready")
	return e
}

func TestGone(t *testing.T) {
	if idleTime < 10*time.Minute || maxStreams < 24 {
		t.Fatal("too short or too few places")
	}
	e := stalled(t)
	req := header("only.test")
	var held []net.Conn
	for range maxStreams {
		c := e.stream(t, req)
		var ack [1]byte
		_, err := io.ReadFull(c, ack[:])
		check(t, err)
		held = append(held, c)
	}
	rejected(t, e.stream(t, req))
	for _, c := range held {
		c.Close()
	}
	start := time.Now()
	for {
		probe := e.stream(t, req)
		var ack [1]byte
		n, _ := probe.Read(ack[:])
		probe.Close()
		if n == 1 {
			break
		}
		if time.Since(start) > 6*time.Second {
			t.Fatal("no place released")
		}
		time.Sleep(100 * time.Millisecond)
	}
	t.Logf("available after %v", time.Since(start))
	e.control.Close()
	e.word(t, "stopped")
	e.finish(t)
}

func TestBlockedUpload(t *testing.T) {
	// A full send queue stops the copier reading EOF from the client.
	a, b := pair(unix.SOCK_STREAM)
	c, d := pair(unix.SOCK_STREAM)
	defer d.Close()
	client := testStream(t, a)
	in := testStream(t, b)
	out := testStream(t, c)
	defer client.Close()
	defer in.Close()
	defer out.Close()
	done := make(chan struct{})
	go func() { relay(in, out, idleTime); close(done) }()
	check(t, client.SetWriteDeadline(time.Now().Add(200*time.Millisecond)))
	if n, err := client.Write(make([]byte, 2<<20)); n == 0 || !os.IsTimeout(err) {
		t.Fatal("upload did not stall")
	}
	client.Close()
	select {
	case <-done:
	case <-time.After(6 * time.Second):
		t.Fatal("client gone, relay still writing")
	}
}
func testStream(t *testing.T, f *os.File) *net.UnixConn {
	defer f.Close()
	c, err := net.FileConn(f)
	check(t, err)
	return c.(*net.UnixConn)
}

// The review's hostile load. The site never reads. Clients upload, leave and
// come back eight at a time, and the stack keeps what each of them left behind.
func TestStalledUploads(t *testing.T) {
	t.Parallel()
	check(t, self("rss").Run())
	e := stalled(t)
	start := time.Now()
	payload := make([]byte, 2<<20)
	var opened atomic.Int64
	var over atomic.Bool
	for range 8 {
		go func() {
			for !over.Load() {
				a, b := pair(unix.SOCK_STREAM)
				c := testStream(t, a)
				if pass(int(e.control.Fd()), b) != nil {
					c.Close()
					return
				}
				c.SetDeadline(time.Now().Add(time.Second))
				c.Write(header("only.test"))
				if n, _ := c.Read(make([]byte, 1)); n == 1 {
					opened.Add(1)
					c.SetDeadline(time.Now().Add(300 * time.Millisecond))
					c.Write(payload)
				} else {
					time.Sleep(100 * time.Millisecond) // No place yet.
				}
				c.Close()
			}
		}()
	}
	check(t, e.out.SetReadDeadline(start.Add(100*time.Second)))
	out, err := io.ReadAll(e.out)
	over.Store(true)
	check(t, err)
	check(t, e.cmd.Wait())
	peak := e.cmd.ProcessState.SysUsage().(*syscall.Rusage).Maxrss
	t.Logf("%d uploads abandoned in %v, peak %d KiB", opened.Load(), time.Since(start), peak/1024)
	if string(out) != "stopped\n" || opened.Load() < maxStreams || peak > maxMemory+16<<20 {
		t.Fatalf("got %q", out)
	}
}

// Compile the actual launcher from the manual with the supplied ProxyKit types.
// No Keychain call, application settings, provider or network is involved.
func TestSwift(t *testing.T) {
	engine := os.Getenv("ENGINE")
	if engine == "" {
		t.Skip("build.sh supplies the newly linked engine")
	}
	dir := t.TempDir()
	read := func(name string) string { b, err := os.ReadFile(name); check(t, err); return string(b) }
	fixture := func(name, s string) string {
		path := filepath.Join(dir, name+".swift")
		check(t, os.WriteFile(path, []byte(s), 0600))
		return path
	}
	use := read("USE.md")
	_, code, ok := strings.Cut(use, "```swift\n")
	code, _, end := strings.Cut(code, "\n```")
	if !ok || !end || strings.Contains(code, "Socket.dial") || strings.Contains(code, "blockIfDown") {
		t.Fatal("missing or unsafe Swift launcher")
	}
	for _, required := range []string{"NSWorkspace.didWakeNotification", "monitor.pathUpdateHandler", "local == link.address", "self.generation == ticket", "wgDeliver(pid, writer.fileDescriptor, secret)", "SecCodeCheckValidity", "kSecAttrAccessibleWhenUnlockedThisDeviceOnly"} {
		if !strings.Contains(code, required) {
			t.Fatalf("missing %q", required)
		}
	}
	dest := fixture("Destination", strings.Replace(read("../reference/Destination.swift"), "import HelperCore", "", 1))
	relay := fixture("Relay", strings.Replace(read("../reference/Socket+Relay.swift"), "{ send(to,", "{ Darwin.send(to,", 1))
	main := fixture("main", code+"\n"+swiftTest)
	exe := filepath.Join(dir, "swift-check")
	command := func(name string, args ...string) string {
		t.Helper()
		b, err := exec.Command(name, args...).CombinedOutput()
		if err != nil {
			t.Fatalf("%s failed (%v): %s", name, err, b)
		}
		return string(b)
	}
	args := []string{"-swift-version", "6", "-j", "2", "-module-cache-path", filepath.Join(dir, "modules"), main, dest, relay, "../reference/Socket.swift", "../reference/HTTPRequest.swift", "../reference/Upstream.swift"}
	command("/usr/bin/swiftc", append([]string{"-typecheck"}, args...)...)
	command("/usr/bin/swiftc", append([]string{"-o", exe}, args...)...)
	hash := func(path string) string {
		for _, line := range strings.Split(command("/usr/bin/codesign", "-dvvv", path), "\n") {
			if digest, ok := strings.CutPrefix(line, "CDHash="); ok && len(digest) == 40 {
				return digest
			}
		}
		t.Fatal("missing code hash")
		return ""
	}
	path, err := filepath.EvalSymlinks(engine)
	check(t, err)
	path, err = filepath.Abs(path)
	check(t, err)
	alias := filepath.Join(dir, "alias")
	check(t, os.Symlink(path, alias))
	t.Log(strings.TrimSpace(command(exe, alias, path, hash(engine), hash(exe))))
}

const swiftTest = `
func mustRefuse(_ action: () throws -> Void) {
    do { try action(); exit(31) } catch {}
}

extension WGRoute {
    fileprivate func exerciseRecovery() throws {
        receive("ready", 0)
        for _ in 0..<32 { receive("server not answering", 0) }
        try q.sync { try requireWG(ready && generation == 0) }
        receive("stopped", 0)
        receive("ready", 0)
        try q.sync { try requireWG(!ready && generation == 1) }
    }
}
func exerciseSwift() throws {
    let a = CommandLine.arguments
    if a.count == 2 {
        guard fcntl(Int32(a[1])!, F_GETFD) == -1, errno == EBADF else { exit(10) }
        var b: UInt8 = 1
        guard Darwin.write(1, &b, 1) == 1 else { exit(11) }
        raise(SIGSTOP)
        exit(12)
    }
    let path = try wgPath(URL(fileURLWithPath: a[1]))
    try requireWG(path == a[2])
    _ = try wgCheck(path, wgBinary)
    _ = try wgCheck(wgPath(URL(fileURLWithPath: "engine.sb")), wgSandbox)
    try requireWG(wgCDHash == a[3])
    mustRefuse { _ = try wgCheck(path, wgSandbox) }
    let (mine, child) = try wgPair()
    let unexpected = fcntl(child.fd, F_DUPFD, 100)
    try requireWG(unexpected >= 100)
    defer { close(unexpected) }
    let input = Pipe()
    let pid = try wgSpawn(a[0], [String(unexpected)],
                          [(input.fileHandleForReading.fileDescriptor, 0), (child.fd, 1)])
    let link = WGLink(mine, Data(), pid)
    var done = false
    defer { if !done { link.stop(); usleep(2_400_000) } }
    let ack = try mine.read(1)
    try requireWG(ack == [1])
    try wgRunning(pid, a[4])
    var refused = false
    do { try wgDeliver(pid, input.fileHandleForWriting.fileDescriptor, Data(repeating: 1, count: 32)) }
    catch { refused = true }
    try requireWG(refused)
    try input.fileHandleForWriting.close()
    let stray = try input.fileHandleForReading.readToEnd()
    try requireWG(stray?.isEmpty != false)
    link.stop()
    usleep(200_000)
    try requireWG(kill(pid, 0) == 0)
    link.stop()
    usleep(2_200_000)
    try requireWG(waitpid(pid, nil, WNOHANG) == -1 && errno == ECHILD)

    done = true
    let route = WGRoute()
    let req = "CONNECT only.test:443 HTTP/1.1\r\n"
    let auth = "Proxy-Authorization: Basic " + Data(route.credential.utf8).base64EncodedString()
    let target = try route.authorise(req + auth)
    try requireWG(target.host == "only.test")
    for h in [req, req + auth + "\r\n" + auth, req + "Proxy-Authorization: Basic eA==",
              "CONNECT only.test:80 HTTP/1.1\r\n" + auth, "GET http://only.test HTTP/1.1\r\n" + auth] {
        mustRefuse { _ = try route.authorise(h) }
    }
    let item = wgItem("fixture")
    try requireWG(item[kSecUseDataProtectionKeychain as String] as? Bool == true)
    mustRefuse { _ = try wgKeyResult(errSecMissingEntitlement, Data(count: 32) as CFData) }
    mustRefuse { _ = try wgKeyResult(errSecSuccess, Data(count: 31) as CFData) }
    let settings = WGSettings(directory: URL(fileURLWithPath: "."), profileID: "fixture", peer: Data(),
                              ip: "", port: 0, local: [], dns: [], rules: [])
    for failure in 1...3 {
        var step = 0
        func advance() throws { step += 1; try requireWG(step != failure) }
        mustRefuse {
            try route.enable(bindOrReuse: advance, validate: { try advance(); return settings },
                             installAndVerify: advance)
        }
        try requireWG(step == failure)
        mustRefuse { _ = try route.open(req + auth) }
    }
    var r = WGRecovery()
    try WGRoute().exerciseRecovery()
    for seconds in [3, 6, 12, 24, 48, 60, 60] { try requireWG(r.delay == seconds); r.attempted() }
    print("pins, canonical path, launch, key refusal, forced stop, reap, blocking and retry checks passed")
}
do { try exerciseSwift() } catch { print("Swift check failed"); exit(32) }
`

// Go past the cut-off, then either keep the memory or drop it.
func memoryProbe(keep bool) {
	data := make([]byte, maxMemory)
	for i := 0; i < len(data); i += 4096 {
		data[i] = 1
	}
	if held() < maxMemory {
		os.Exit(3)
	}
	if !keep {
		data = nil
		debug.FreeOSMemory()
	}
	bounded()
	runtime.KeepAlive(data)
	status("ready")
}

func TestMemoryNow(t *testing.T) {
	for mode, want := range map[string]string{"release": "ready\n", "retain": "stopped\n"} {
		cmd := self(mode)
		out, err := cmd.Output()
		check(t, err)
		peak := cmd.ProcessState.SysUsage().(*syscall.Rusage).Maxrss
		if string(out) != want || peak < maxMemory {
			t.Fatalf("%s: got %q, peak %d", mode, out, peak)
		}
	}
}

func BenchmarkHeld(b *testing.B) {
	for b.Loop() {
		held()
	}
}
