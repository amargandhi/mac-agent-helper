package main

import (
	"bytes"
	"net/netip"
	"strings"
	"testing"
)

const fields = "1.2.3.4:51820 10.0.0.2 10.0.0.53 only.test,.example.test 0 0"

func header(h string) []byte { return append([]byte{byte(len(h))}, h...) }

func TestPolicy(t *testing.T) {
	p := settings(fields)
	if p == nil || p.mtu != 1280 || p.keep != 0 {
		t.Fatal("defaults")
	}
	for _, s := range []string{"only.test", "example.test", "a.b.example.test", strings.Repeat("a", 63) + ".example.test"} {
		if p.request(bytes.NewReader(header(s))) != s {
			t.Fatal(s)
		}
	}
	for _, s := range []string{"", "127.0.0.1", "127.1", "0x7f.0x1", "2130706433", "::1", "[::1]",
		"localhost", "a.local", "a.localhost", "a", "a..b", "-.test", "-a.test", "a-.test", "a_b.test", "a.123", "a.é", "A.test",
		"a.test.", "test", "a.\x00test", "a.test:80", "a.test:443", "udp://a.test", "a.test\n", "*.test", "a.test/b", strings.Repeat("a", 64) + ".test", strings.Repeat("abcd.", 51) + "test"} {
		if hostname(s) || settings(strings.Replace(fields, "only.test", s, 1)) != nil || p.allows(s) {
			t.Errorf("invalid %q", s)
		}
	}
	for _, s := range []string{"x.only.test", "badexample.test", "example.test.attacker.net", "unlisted.test", "a..example.test",
		"ONLY.test", "example.test:80", "a.example.test:443", "udp:example.test", "1.2.3.4", "[2606:4700::1]"} {
		if p.request(bytes.NewReader(header(s))) != "" {
			t.Errorf("admitted %q", s)
		}
	}
	for _, b := range [][]byte{nil, {0}, {254}, {255}, {5, 3, 0, 1, 127, 0, 0, 1, 1, 187}, header("example.test")[:6], bytes.Repeat([]byte{255}, 8192)} {
		if p.request(bytes.NewReader(b)) != "" {
			t.Error("bad frame")
		}
	}
	for i, set := range [][]string{
		{"127.0.0.1:51820", "vpn.test:443", "1.2.3.4:0", "1.2.3.4:65536", "[::1]:1", "10.0.0.2:443", "1.2.3.4:01", "0.0.0.0:1", "[::ffff:1.1.1.1]:1"},
		{"bad", "::", "127.0.0.1", "10.0.0.2,10.0.0.3", "10.0.0.2/32", "[::1]", "fe80::1%lo0", "10.0.0.2,"},
		{"dns.test", "0.0.0.0", "::1", "fd00::1", "10.0.0.2", "10.0.0.1,10.0.0.1", "10.0.0.1,10.0.0.3,10.0.0.4", "224.1.1.1"},
		{"a.test,a.test", ".com", "..a.test", strings.Repeat("x.test,", 32) + "a.test"},
		{"1279", "1421", "-1", "01280", "abc", "+1280"}, {"1", "9", "121", "-3", "00", "0\n", "999999999999999999999999"},
	} {
		for _, bad := range append(set, "") {
			f := strings.Split(fields, " ")
			f[i] = bad
			if settings(strings.Join(f, " ")) != nil {
				t.Errorf("field %d accepted %q", i, bad)
			}
		}
	}
	for _, bad := range []string{"", fields + " ", fields + " extra", fields + "\x00", fields[1:5]} {
		if settings(bad) != nil {
			t.Error("framing")
		}
	}
}

func TestAddresses(t *testing.T) {
	p := settings(fields)
	dual := settings("1.1.1.1:53 10.0.0.2,fd00::2 10.0.0.53,fd00::53 .example.test 1420 25")
	if dual == nil {
		t.Fatal("dual stack")
	}
	for _, raw := range strings.Fields(`0.0.0.0 0.2.3.4 10.0.0.1 100.64.0.1 100.127.255.255 127.0.0.2 169.254.169.254 172.31.255.255
		192.0.0.9 192.0.2.1 192.31.196.1 192.52.193.1 192.88.99.1 192.168.1.1 192.175.48.1 198.19.255.255 198.51.100.2
		203.0.113.1 224.0.0.1 239.1.2.3 240.0.0.1 255.255.255.255 :: ::1 ::ffff:1.1.1.1 ::ffff:127.0.0.1 64:ff9b::1
		100::1 2001::1 2001:2::1 2001:20::1 2001:db8::1 2002:7f00:1::1 2620:4f:8000::1 3ffe:: 3fff::1 fc00::1 fe80::1 ff02::1 2606::1%en0`) {
		if public(netip.MustParseAddr(raw)) || len(dual.targets([]string{"1.1.1.1", "8.8.8.8", raw})) != 0 {
			t.Error(raw)
		}
	}
	choices := dual.targets([]string{"2606:4700:4700::1111", "2606:4700:4700::1111", "2606:4700:4700::1001", "1.1.1.1"})
	if len(choices) != 2 || !choices[0].Is6() || !choices[1].Is4() {
		t.Fatal("no IPv4 fallback")
	}
	v6 := []string{"2606:4700:4700::1111"}
	if len(p.targets(v6)) != 0 || len(dual.targets(v6)) != 1 || len(p.targets([]string{"bad"})) != 0 || len(p.targets([]string{"93.184.216.34"})) != 1 {
		t.Error("family")
	}
}

func FuzzSettings(f *testing.F) {
	f.Add(fields)
	f.Add("")
	f.Add(strings.Repeat("a", maxSettings))
	f.Fuzz(func(t *testing.T, s string) {
		if len(s) > maxSettings {
			return
		}
		if p := settings(s); p != nil && (len(p.dns) == 0 || len(p.local) == 0 || len(p.hosts) == 0 || p.server.Port() == 0 || p.mtu < 1280) {
			t.Fatal("invalid settings")
		}
	})
}

func FuzzRequest(f *testing.F) {
	p := settings(fields)
	f.Add(header("api.example.test"))
	f.Add([]byte{255})
	f.Add([]byte{})
	f.Fuzz(func(t *testing.T, b []byte) {
		r := bytes.NewReader(b)
		name := p.request(r)
		if len(b)-r.Len() > 254 || name != "" && (!hostname(name) || !p.allows(name) || !bytes.Equal(header(name), b[:len(b)-r.Len()])) {
			t.Fatal("bad frame")
		}
	})
}
