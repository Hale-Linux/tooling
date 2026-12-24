// Command hale-vm starts test machines and drives them like a person would: it presses keys, moves
// the pointer, takes pictures, and runs commands over the serial line.
package main

import (
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const usage = `usage: hale-vm [-n NAME] COMMAND

  start [flags]             start the machine (hale-vm start -h lists the flags)
  stop [SECONDS]            shut down, waiting up to SECONDS for a clean end, then switch off
  status                    is it running, and how much memory it takes
  shot FILE.png             take a picture of the screen
  key CHORD...              press keys: enter, tab, meta, f2, ctrl+alt+shift+esc
  hold CHORD MILLISECONDS   keep keys pressed
  type [-l us|tr] TEXT      type text
  click X Y [right]         click at a place given in thousandths of the screen
  move X Y                  move the pointer
  sh [-t SECONDS] COMMAND   run a command in the root shell on the serial line
  wait [-t SECONDS] REGEXP  wait until the serial log contains it
`

func main() {
	name := flag.String("n", "hale", "name of the machine")
	flag.Usage = func() { fmt.Fprint(os.Stderr, usage) }
	flag.Parse()
	if flag.NArg() == 0 {
		flag.Usage()
		os.Exit(64)
	}
	cache, err := os.UserCacheDir()
	if err != nil {
		fail(err)
	}
	if !filepath.IsLocal(*name) || strings.Contains(*name, "/") {
		fail(errors.New("the name must be a plain word"))
	}
	if err := run(machine{dir: filepath.Join(cache, "hale", "vm", *name)}, flag.Arg(0), flag.Args()[1:]); err != nil {
		fail(err)
	}
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "hale-vm:", err)
	os.Exit(1)
}

func run(v machine, command string, args []string) error {
	switch command {
	case "start":
		return start(v, args)
	case "stop":
		seconds := 0
		if len(args) > 0 {
			var err error
			if seconds, err = strconv.Atoi(args[0]); err != nil {
				return err
			}
		}
		return v.stop(time.Duration(seconds) * time.Second)
	case "status":
		return status(v)
	case "sh":
		return shell(v, args)
	case "wait":
		flags := flag.NewFlagSet("wait", flag.ExitOnError)
		seconds := flags.Int("t", 60, "seconds to wait")
		_ = flags.Parse(args)
		found, err := v.waitSerial(flags.Arg(0), time.Duration(*seconds)*time.Second)
		if err == nil {
			fmt.Println(found)
		}
		return err
	}
	m, err := dialMonitor(v.path("qmp.sock"))
	if err != nil {
		return err
	}
	defer m.conn.Close()
	return drive(m, command, args)
}

// drive carries out the commands that act on the running machine's keyboard, pointer and screen.
func drive(m *monitor, command string, args []string) error {
	switch command {
	case "shot":
		if len(args) != 1 {
			return errors.New("shot needs one file name")
		}
		file, err := filepath.Abs(args[0])
		if err != nil {
			return err
		}
		_, err = m.do("screendump", map[string]any{"filename": file, "format": "png"})
		return err
	case "key":
		for _, chord := range args {
			k, err := parseChord(chord)
			if err != nil {
				return err
			}
			if err := m.press(k, 40*time.Millisecond); err != nil {
				return err
			}
			time.Sleep(60 * time.Millisecond)
		}
		return nil
	case "hold":
		if len(args) != 2 {
			return errors.New("hold needs keys and milliseconds")
		}
		k, err := parseChord(args[0])
		if err != nil {
			return err
		}
		ms, err := strconv.Atoi(args[1])
		if err != nil {
			return err
		}
		return m.press(k, time.Duration(ms)*time.Millisecond)
	case "type":
		flags := flag.NewFlagSet("type", flag.ExitOnError)
		layout := flags.String("l", "us", "keyboard layout the machine uses: us or tr")
		_ = flags.Parse(args)
		keys, err := typeKeys(strings.Join(flags.Args(), " "), *layout)
		if err != nil {
			return err
		}
		for _, k := range keys {
			if err := m.press(k, 20*time.Millisecond); err != nil {
				return err
			}
		}
		return nil
	case "click", "move":
		if len(args) < 2 {
			return fmt.Errorf("%s needs X and Y", command)
		}
		x, errX := strconv.ParseFloat(args[0], 64)
		y, errY := strconv.ParseFloat(args[1], 64)
		if err := errors.Join(errX, errY, m.point(x, y)); err != nil || command == "move" {
			return err
		}
		time.Sleep(80 * time.Millisecond)
		button := "left"
		if len(args) > 2 {
			button = args[2]
		}
		return m.click(button)
	}
	return fmt.Errorf("unknown command %q", command)
}

func start(v machine, args []string) error {
	flags := flag.NewFlagSet("start", flag.ExitOnError)
	var o options
	flags.IntVar(&o.memory, "mem", 3072, "memory in MiB")
	flags.IntVar(&o.cpus, "cpus", 4, "processors")
	flags.IntVar(&o.reserve, "reserve", 1024, "MiB that must stay free on this computer")
	patience := flags.Int("wait", 0, "seconds to wait for enough free memory")
	flags.StringVar(&o.size, "size", "1920x1080", "screen size")
	disks := flags.String("disk", "", "disk images, separated by commas; NAME.qcow2:40G makes a missing one")
	flags.StringVar(&o.iso, "iso", "", "installation medium")
	flags.StringVar(&o.kernel, "kernel", "", "start this kernel directly")
	flags.StringVar(&o.initrd, "initrd", "", "with this initramfs")
	flags.StringVar(&o.args, "append", "", "and these kernel arguments")
	flags.BoolVar(&o.bios, "bios", false, "old BIOS in place of UEFI")
	flags.BoolVar(&o.secure, "secureboot", false, "firmware that can enforce Secure Boot")
	flags.BoolVar(&o.gl, "gl", false, "3D acceleration through this computer's graphics card")
	flags.BoolVar(&o.window, "window", false, "show the machine in a window, to use it by hand")
	flags.BoolVar(&o.diskFirst, "disk-first", false, "start from the medium only while the disks hold no system")
	offline := flags.Bool("offline", false, "no network card")
	_ = flags.Parse(args)
	o.network = !*offline
	for _, disk := range strings.Split(*disks, ",") {
		if disk == "" {
			continue
		}
		file, size, _ := strings.Cut(disk, ":")
		if _, err := os.Stat(file); err != nil && size != "" {
			if out, err := exec.Command("qemu-img", "create", "-q", "-f", "qcow2", file, size).CombinedOutput(); err != nil {
				return fmt.Errorf("%s: %w", strings.TrimSpace(string(out)), err)
			}
		}
		o.disks = append(o.disks, file)
	}
	if err := waitForMemory(o.memory+o.reserve, time.Duration(*patience)*time.Second); err != nil {
		return err
	}
	return v.start(o)
}

func status(v machine) error {
	pid := v.pid()
	if pid == 0 {
		return errors.New("not running")
	}
	text, err := os.ReadFile(fmt.Sprintf("/proc/%d/status", pid))
	if err != nil {
		return err
	}
	for _, line := range strings.Split(string(text), "\n") {
		if strings.HasPrefix(line, "VmRSS:") {
			fmt.Printf("running, process %d, takes %s of memory\n", pid, strings.TrimSpace(strings.TrimPrefix(line, "VmRSS:")))
		}
	}
	return nil
}

func shell(v machine, args []string) error {
	flags := flag.NewFlagSet("sh", flag.ExitOnError)
	seconds := flags.Int("t", 30, "seconds to wait for the end of the command")
	_ = flags.Parse(args)
	out, code, err := v.shell(strings.Join(flags.Args(), " "), time.Duration(*seconds)*time.Second)
	if out != "" {
		fmt.Println(out)
	}
	if err != nil {
		return err
	}
	if code != 0 {
		return fmt.Errorf("the command ended with %d", code)
	}
	return nil
}
