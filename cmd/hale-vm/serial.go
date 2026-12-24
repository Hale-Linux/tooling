package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"errors"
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
	return converse(conn, command, time.Now().Add(patience))
}

// converse types the command and reads the answer. While the machine starts, messages of the system get
// into the line that is being typed; the shell therefore checks what arrived, and the line is typed again
// until it arrives whole. It never runs twice.
func converse(conn net.Conn, command string, end time.Time) (string, int, error) {
	for try := 0; time.Now().Before(end); try++ {
		if err := waitPrompt(conn, end); err != nil {
			return "", 0, err
		}
		mark := strconv.FormatInt(time.Now().UnixNano(), 36)
		if err := send(conn, lineFor(command, mark)); err != nil {
			return "", 0, err
		}
		out, code, begun, err := listen(conn, mark, end)
		if begun || err != nil {
			return out, code, err
		}
		_, _ = conn.Write([]byte{3}) // Ctrl+C: leave whatever the shell made of the broken line
	}
	return "", 0, errors.New("the command never arrived whole")
}

// lineFor is what gets typed. The marks are put together by the shell, so that the echo of the line does
// not contain them.
func lineFor(command, mark string) string {
	text := base64.StdEncoding.EncodeToString([]byte(command))
	sum := sha256.Sum256([]byte(text))
	return fmt.Sprintf(" stty -echo; c=%s; if [ \"$(printf %%s \"$c\" | sha256sum | cut -c1-16)\" = %x ]; then"+
		" printf '\\n%%s%%s\\n' BEGIN- %s; echo $c | base64 -d | env TERM=dumb NO_COLOR=1 SYSTEMD_PAGER= PAGER=cat SYSTEMD_COLORS=0 bash 2>&1;"+
		" printf '\\n%%s%%s-%%d-\\n' END- %s $?; else printf '\\n%%s%%s\\n' AGAIN- %s; fi\n", text, sum[:8], mark, mark, mark)
}

// listen reads until the marked command has ended. begun is false when it was not started at all.
func listen(conn net.Conn, mark string, end time.Time) (out string, code int, begun bool, err error) {
	var seen []byte
	start := time.Now().Add(5 * time.Second)
	for buffer := make([]byte, 65536); ; {
		limit := end
		if !begun && start.Before(end) {
			limit = start
		}
		if err := conn.SetReadDeadline(limit); err != nil {
			return "", 0, begun, err
		}
		n, readErr := conn.Read(buffer)
		seen = append(seen, buffer[:n]...)
		begun = begun || bytes.Contains(seen, []byte("BEGIN-"+mark))
		out, code, done := answer(seen, mark)
		switch {
		case done:
			return out, code, true, nil
		case !begun && bytes.Contains(seen, []byte("AGAIN-"+mark)):
			return "", 0, false, nil
		case errors.Is(readErr, os.ErrDeadlineExceeded) && !begun:
			return "", 0, false, nil
		case readErr != nil:
			return out, 0, begun, fmt.Errorf("no answer from the shell: %w", readErr)
		}
	}
}

// prompt is what the shell shows when it waits for a command, with or without control sequences around it.
var prompt = regexp.MustCompile(`sh-[0-9.]+# (\x1b\[[0-9;?]*[a-zA-Z])*$`)

// waitPrompt presses Enter until the shell answers with its prompt. A command that is typed earlier would go
// to whatever reads the serial line at that moment, such as the boot menu, where every letter does something.
func waitPrompt(conn net.Conn, end time.Time) error {
	var seen []byte
	buffer := make([]byte, 65536)
	for time.Now().Before(end) {
		if _, err := conn.Write([]byte("\n")); err != nil {
			return err
		}
		if err := conn.SetReadDeadline(time.Now().Add(time.Second)); err != nil {
			return err
		}
		for {
			n, err := conn.Read(buffer)
			seen = append(seen, buffer[:n]...)
			if prompt.Match(seen) {
				return nil
			}
			if errors.Is(err, os.ErrDeadlineExceeded) {
				break
			}
			if err != nil {
				return err
			}
		}
	}
	return errors.New("the shell on the serial line did not show its prompt")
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
