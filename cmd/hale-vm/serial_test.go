package main

import "testing"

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
