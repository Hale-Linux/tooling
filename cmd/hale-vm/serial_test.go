package main

import (
	"net"
	"strings"
	"testing"
	"time"
)

func TestAnswer(t *testing.T) {
	for name, c := range map[string]struct {
		seen, out string
		code      int
		done      bool
	}{
		"boot messages only":   {"[ OK ] Started something\r\n", "", 0, false},
		"still running":        {"[ OK ]\r\nBEGIN-m1\r\nhalf", "half", 0, false},
		"ended":                {"noise\r\nBEGIN-m1\r\none\r\ntwo\r\n\r\nEND-m1-0-\r\n# ", "one\ntwo", 0, true},
		"ended with an error":  {"BEGIN-m1\r\nEND-m1-7-", "", 7, true},
		"answer to an old one": {"BEGIN-m0\r\nold\r\nEND-m0-3-", "", 0, false},
	} {
		out, code, done := answer([]byte(c.seen), "m1")
		if out != c.out || code != c.code || done != c.done {
			t.Errorf("%s: got %q, %d, %v", name, out, code, done)
		}
	}
}

func TestPrompt(t *testing.T) {
	for text, want := range map[string]bool{
		"\r\n\x1b[?2004hsh-5.3# ":    true,
		"sh-5.3# \x1b[?2004h":        true,
		"sh-5.3# ls\r\n":             false,
		"Hale 0.1 (ttyS0)\r\n":       false,
		"*Hale 0.1 (ostree:0)  \r\n": false,
	} {
		if got := prompt.MatchString(text); got != want {
			t.Errorf("%q: got %v", text, got)
		}
	}
}

// The boot menu must only ever get Enter, never a letter of the command.
func TestShellWaitsForPrompt(t *testing.T) {
	ours, theirs := net.Pipe()
	defer ours.Close()
	early := make(chan string, 1)
	go func() {
		defer theirs.Close()
		buffer, seen := make([]byte, 64), ""
		for range 2 {
			n, _ := theirs.Read(buffer)
			seen += string(buffer[:n])
		}
		early <- seen
		_, _ = theirs.Write([]byte("[  OK  ] Reached target\r\nsh-5.3# "))
	}()
	if err := waitPrompt(ours, time.Now().Add(5*time.Second)); err != nil {
		t.Fatal(err)
	}
	if got := <-early; strings.Trim(got, "\n") != "" {
		t.Errorf("typed %q before the prompt", got)
	}
}
