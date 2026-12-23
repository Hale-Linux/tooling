package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"time"
)

// monitor talks to a running QEMU over its machine protocol.
type monitor struct {
	conn net.Conn
	in   *bufio.Reader
}

func dialMonitor(socket string) (*monitor, error) {
	conn, err := net.DialTimeout("unix", socket, 3*time.Second)
	if err != nil {
		return nil, err
	}
	m := &monitor{conn: conn, in: bufio.NewReader(conn)}
	if _, err := m.in.ReadBytes('\n'); err != nil { // the greeting
		return nil, errors.Join(err, conn.Close())
	}
	if _, err := m.do("qmp_capabilities", nil); err != nil {
		return nil, errors.Join(err, conn.Close())
	}
	return m, nil
}

func (m *monitor) do(command string, arguments any) (json.RawMessage, error) {
	request := map[string]any{"execute": command}
	if arguments != nil {
		request["arguments"] = arguments
	}
	if err := m.conn.SetDeadline(time.Now().Add(20 * time.Second)); err != nil {
		return nil, err
	}
	if err := json.NewEncoder(m.conn).Encode(request); err != nil {
		return nil, err
	}
	for {
		line, err := m.in.ReadBytes('\n')
		if err != nil {
			return nil, err
		}
		var answer struct {
			Return json.RawMessage `json:"return"`
			Error  *struct{ Desc string }
			Event  string
		}
		if err := json.Unmarshal(line, &answer); err != nil {
			return nil, err
		}
		if answer.Error != nil {
			return nil, fmt.Errorf("%s: %s", command, answer.Error.Desc)
		}
		if answer.Event == "" {
			return answer.Return, nil
		}
	}
}

func event(code string, down bool) map[string]any {
	return map[string]any{"type": "key", "data": map[string]any{
		"down": down, "key": map[string]any{"type": "qcode", "data": code}}}
}

// press holds the modifiers and the key for the given time, then lets go in reverse order.
func (m *monitor) press(k key, hold time.Duration) error {
	codes := append(append([]string{}, k.mods...), k.code)
	for _, code := range codes {
		if err := m.send(event(code, true)); err != nil {
			return err
		}
	}
	time.Sleep(hold)
	for i := len(codes) - 1; i >= 0; i-- {
		if err := m.send(event(codes[i], false)); err != nil {
			return err
		}
	}
	time.Sleep(15 * time.Millisecond)
	return nil
}

func (m *monitor) send(events ...map[string]any) error {
	_, err := m.do("input-send-event", map[string]any{"events": events})
	return err
}

// point moves the pointer to a place given in thousandths of the screen.
func (m *monitor) point(x, y float64) error {
	axis := func(name string, v float64) map[string]any {
		return map[string]any{"type": "abs", "data": map[string]any{"axis": name, "value": int(v / 1000 * 32767)}}
	}
	return m.send(axis("x", x), axis("y", y))
}

func (m *monitor) click(button string) error {
	press := func(down bool) error {
		return m.send(map[string]any{"type": "btn", "data": map[string]any{"button": button, "down": down}})
	}
	if err := press(true); err != nil {
		return err
	}
	time.Sleep(60 * time.Millisecond)
	return press(false)
}
