package main

import (
	"reflect"
	"slices"
	"strings"
	"testing"
)

func TestParseChord(t *testing.T) {
	got, err := parseChord("Ctrl+Alt+Shift+Esc")
	if want := (key{code: "esc", mods: []string{"ctrl", "alt", "shift"}}); err != nil || !reflect.DeepEqual(got, want) {
		t.Fatalf("got %+v, %v", got, err)
	}
	if got, err := parseChord("meta"); err != nil || got.code != "meta_l" {
		t.Fatalf("got %+v, %v", got, err)
	}
	for _, bad := range []string{"", "x+a", "ctrl+"} {
		if _, err := parseChord(bad); err == nil {
			t.Errorf("%q was accepted", bad)
		}
	}
}

func TestTypeKeys(t *testing.T) {
	for _, c := range []struct{ layout, text, want string }{
		{"us", "Ab1!", "shift-a b 1 shift-1"},
		{"tr", "Iğdır i@", "shift-i bracket_left d i r spc apostrophe alt_r-q"},
	} {
		keys, err := typeKeys(c.text, c.layout)
		if err != nil {
			t.Fatal(err)
		}
		var got []string
		for _, k := range keys {
			got = append(got, strings.Join(append(slices.Clone(k.mods), k.code), "-"))
		}
		if strings.Join(got, " ") != c.want {
			t.Errorf("%s: got %v, want %s", c.text, got, c.want)
		}
	}
	if _, err := typeKeys("ğ", "us"); err == nil {
		t.Error("the US layout has no ğ")
	}
}

func TestCommandLine(t *testing.T) {
	v := machine{dir: "/x"}
	args, err := options{memory: 2048, cpus: 2, size: "1366x768", iso: "/a.iso", disks: []string{"/d.qcow2"}, network: true}.commandLine(v)
	if err != nil {
		t.Fatal(err)
	}
	line := strings.Join(args, " ")
	for _, want := range []string{"xres=1366,yres=768", "file=/a.iso", "OVMF_CODE.4m.fd", "drive=disk0,bootindex=2", "-nic user"} {
		if !strings.Contains(line, want) {
			t.Errorf("%q is missing in %s", want, line)
		}
	}
	if _, err := (options{size: "big"}).commandLine(v); err == nil {
		t.Error("a wrong screen size was accepted")
	}
}
