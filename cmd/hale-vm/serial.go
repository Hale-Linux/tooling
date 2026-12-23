package main

import (
	"bytes"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"os"
	"regexp"
	"strconv"
	"time"
)

// shell runs a command in the root shell that systemd.debug_shell=ttyS0 opens on the serial line.
// It returns what the command printed and its exit code.
func (v machine) shell(command string, patience time.Duration) (string, int, error) {
	conn, err := net.DialTimeout("unix", v.path("serial.sock"), 3*time.Second)
	if err != nil {
		return "", 0, err
	}
	defer conn.Close()
	if err := conn.SetDeadline(time.Now().Add(patience)); err != nil {
		return "", 0, err
	}
	mark := strconv.FormatInt(time.Now().UnixNano(), 36)
	// The marks are put together by the shell, so the echo of this line does not contain them.
	line := fmt.Sprintf(" stty -echo; printf '\\n%%s%%s\\n' BEGIN- %s; echo %s | base64 -d | env SYSTEMD_PAGER= PAGER=cat SYSTEMD_COLORS=0 bash 2>&1; printf '\\n%%s%%s-%%d-\\n' END- %s $?\n",
		mark, base64.StdEncoding.EncodeToString([]byte(command)), mark)
	if err := send(conn, line); err != nil {
		return "", 0, err
	}
	var seen []byte
	for buffer := make([]byte, 65536); ; {
		n, err := conn.Read(buffer)
		seen = append(seen, buffer[:n]...)
		out, code, done := answer(seen, mark)
		if done {
			return out, code, nil
		}
		if err != nil {
			return out, 0, fmt.Errorf("no answer from the shell: %w", err)
		}
	}
}

// answer cuts out what the marked command printed so far, and tells whether it has ended and how.
func answer(seen []byte, mark string) (out string, code int, done bool) {
	_, text, begun := bytes.Cut(seen, []byte("BEGIN-"+mark))
	if !begun {
		return "", 0, false
	}
	if at := regexp.MustCompile("END-" + mark + `-(\d+)-`).FindSubmatchIndex(text); at != nil {
		code, _ = strconv.Atoi(string(text[at[2]:at[3]]))
		text, done = text[:at[0]], true
	}
	return string(bytes.Trim(bytes.ReplaceAll(text, []byte("\r"), nil), "\n")), code, done
}

// send writes in small pieces, a terminal line holds at most 4095 characters.
func send(conn net.Conn, line string) error {
	for text := []byte(line); len(text) > 0; {
		n := min(len(text), 512)
		if _, err := conn.Write(text[:n]); err != nil {
			return err
		}
		text = text[n:]
		time.Sleep(2 * time.Millisecond)
	}
	return nil
}

// waitSerial waits until the serial log contains the pattern.
func (v machine) waitSerial(pattern string, patience time.Duration) (string, error) {
	want, err := regexp.Compile(pattern)
	if err != nil {
		return "", err
	}
	for deadline := time.Now().Add(patience); time.Now().Before(deadline); time.Sleep(200 * time.Millisecond) {
		file, err := os.Open(v.path("serial.log"))
		if err != nil {
			continue
		}
		text, _ := io.ReadAll(file)
		_ = file.Close()
		if found := want.Find(text); found != nil {
			return string(found), nil
		}
		if v.pid() == 0 {
			return "", fmt.Errorf("the machine stopped")
		}
	}
	return "", fmt.Errorf("%q did not appear", pattern)
}
