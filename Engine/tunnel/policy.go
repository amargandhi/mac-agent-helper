package main

import (
	"net/netip"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

type policy struct {
	server     netip.AddrPort
	local, dns []netip.Addr
	hosts      []string
	mtu, keep  int
}

var domain = regexp.MustCompile(`^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$`)

func hostname(s string) bool {
	return len(s) <= 253 && domain.MatchString(s) && !strings.HasSuffix(s, ".localhost") && !strings.HasSuffix(s, ".local")
}

func (p *policy) allows(host string) bool {
	if !hostname(host) {
		return false
	}
	for _, rule := range p.hosts {
		if host == rule || rule[0] == '.' && (host == rule[1:] || strings.HasSuffix(host, rule)) {
			return true
		}
	}
	return false
}

func (p *policy) family(a netip.Addr) bool {
	return slices.ContainsFunc(p.local, func(b netip.Addr) bool { return a.Is4() == b.Is4() })
}

func unicast(a netip.Addr) bool {
	return a.IsGlobalUnicast() && !a.Is4In6() && a.Zone() == ""
}

func settings(s string) *policy {
	f := strings.SplitN(s, " ", 7)
	if len(f) != 6 {
		return nil
	}
	p := &policy{hosts: strings.SplitN(f[3], ",", 33)}
	p.server, _ = netip.ParseAddrPort(f[0])
	if !public(p.server.Addr()) || p.server.Port() == 0 || p.server.String() != f[0] {
		return nil
	}
	for i, field := range f[1:3] {
		for raw := range strings.SplitSeq(field, ",") {
			a, _ := netip.ParseAddr(raw)
			if !unicast(a) || a.String() != raw || slices.Contains(p.local, a) || p.family(a) != (i == 1) {
				return nil
			}
			if i == 0 {
				p.local = append(p.local, a)
			} else {
				if len(p.dns) == 2 || slices.Contains(p.dns, a) {
					return nil
				}
				p.dns = append(p.dns, a)
			}
		}
	}
	for i, h := range p.hosts {
		if i >= 32 || !hostname(strings.TrimPrefix(h, ".")) || slices.Contains(p.hosts[:i], h) {
			return nil
		}
	}
	p.mtu, _ = strconv.Atoi(f[4])
	p.keep, _ = strconv.Atoi(f[5])
	if strconv.Itoa(p.mtu) != f[4] || strconv.Itoa(p.keep) != f[5] {
		return nil
	}
	if p.mtu == 0 {
		p.mtu = 1280
	}
	if p.mtu < 1280 || p.mtu > 1420 || p.keep != 0 && (p.keep < 10 || p.keep > 120) {
		return nil
	}
	return p
}

// IsGlobalUnicast includes private, shared, documentation and reserved space.
func public(a netip.Addr) bool {
	if !unicast(a) || a.IsPrivate() || a.Is6() && !netip.MustParsePrefix("2000::/3").Contains(a) {
		return false
	}
	for _, block := range []string{
		"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "192.31.196.0/24",
		"192.52.193.0/24", "192.88.99.0/24", "192.175.48.0/24", "198.18.0.0/15",
		"198.51.100.0/24", "203.0.113.0/24", "240.0.0.0/4",
		"2001::/23", "2001:db8::/32", "2002::/16", "2620:4f:8000::/48", "3ffe::/16", "3fff::/20",
	} {
		if netip.MustParsePrefix(block).Contains(a) {
			return false
		}
	}
	return true
}

// Validate the entire set before trying either address. Prefer another family.
func (p *policy) targets(answers []string) (out []netip.Addr) {
	for _, raw := range answers {
		a, _ := netip.ParseAddr(raw)
		if !p.family(a) || !public(a) || slices.Contains(p.local, a) || slices.Contains(p.dns, a) {
			return nil
		}
		if len(out) == 0 || len(out) == 1 && a != out[0] {
			out = append(out, a)
		} else if len(out) == 2 && out[0].Is4() == out[1].Is4() && a.Is4() != out[0].Is4() {
			out[1] = a
		}
	}
	return out
}
