package main

import (
	"bufio"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// machine is one virtual machine; everything it needs lives in its own folder.
type machine struct{ dir string }

func (v machine) path(name string) string { return filepath.Join(v.dir, name) }

// options describe how a machine is started.
type options struct {
	memory, cpus, reserve int // MiB, count, MiB that must stay free on this computer
	size                  string
	disks                 []string
	iso                   string
	kernel, initrd, args  string
	bios, secure, gl      bool
	window, diskFirst     bool
	network               bool
}

const firmware = "/usr/share/edk2-ovmf/x64/"

// availableMemory reads how much memory this computer can still give, in MiB.
func availableMemory() (int, error) {
	file, err := os.Open("/proc/meminfo")
	if err != nil {
		return 0, err
	}
	defer file.Close()
	for lines := bufio.NewScanner(file); lines.Scan(); {
		if fields := strings.Fields(lines.Text()); len(fields) > 1 && fields[0] == "MemAvailable:" {
			kib, err := strconv.Atoi(fields[1])
			return kib / 1024, err
		}
	}
	return 0, errors.New("/proc/meminfo has no MemAvailable")
}

// waitForMemory waits until the machine fits without pushing anything else out.
func waitForMemory(need int, patience time.Duration) error {
	for deadline := time.Now().Add(patience); ; time.Sleep(3 * time.Second) {
		free, err := availableMemory()
		if err != nil {
			return err
		}
		if free >= need {
			return nil
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("%d MiB are free, %d MiB are needed", free, need)
		}
	}
}

func (o options) commandLine(v machine) ([]string, error) {
	width, height, ok := strings.Cut(o.size, "x")
	if !ok {
		return nil, fmt.Errorf("size %q is not WIDTHxHEIGHT", o.size)
	}
	args := []string{
		"-name", "hale-test", "-accel", "kvm", "-cpu", "host", "-smp", strconv.Itoa(o.cpus), "-m", strconv.Itoa(o.memory),
		"-nodefaults", "-no-user-config", "-display", "none",
		"-qmp", "unix:" + v.path("qmp.sock") + ",server=on,wait=off",
		"-chardev", "socket,id=serial,path=" + v.path("serial.sock") + ",server=on,wait=off,logfile=" + v.path("serial.log"),
		"-serial", "chardev:serial",
		"-device", "qemu-xhci", "-device", "usb-kbd", "-device", "usb-tablet",
		"-device", "virtio-rng-pci", "-device", "virtio-balloon-pci,free-page-reporting=on",
		"-audiodev", "none,id=silent", "-device", "intel-hda", "-device", "hda-duplex,audiodev=silent",
	}
	card := "virtio-vga"
	if o.gl {
		card = "virtio-vga-gl"
	}
	switch {
	case o.window && o.gl:
		args = append(args, "-display", "gtk,gl=on")
	case o.window:
		args = append(args, "-display", "gtk")
	case o.gl:
		args = append(args, "-display", "egl-headless")
	}
	if o.window {
		// Copy and paste between the window and this computer, for whoever tries Hale by hand.
		args = append(args, "-device", "virtio-serial-pci", "-chardev", "qemu-vdagent,id=clipboard,name=vdagent,clipboard=on",
			"-device", "virtserialport,chardev=clipboard,name=com.redhat.spice.0")
	}
	args = append(args, "-device", fmt.Sprintf("%s,xres=%s,yres=%s", card, width, height))
	if o.network {
		args = append(args, "-nic", "user,model=virtio-net-pci")
	}
	switch {
	case o.secure:
		args = append(args, "-machine", "q35,smm=on", "-global", "driver=cfi.pflash01,property=secure,value=on",
			"-drive", "if=pflash,format=raw,unit=0,readonly=on,file="+firmware+"OVMF_CODE.secboot.4m.fd",
			"-drive", "if=pflash,format=raw,unit=1,file="+v.path("vars-secure.fd"))
	case o.bios:
		args = append(args, "-machine", "q35")
	default:
		args = append(args, "-machine", "q35",
			"-drive", "if=pflash,format=raw,unit=0,readonly=on,file="+firmware+"OVMF_CODE.4m.fd",
			"-drive", "if=pflash,format=raw,unit=1,file="+v.path("vars.fd"))
	}
	first := 1 // place of the medium in the order the firmware tries them
	if o.diskFirst {
		first = len(o.disks) + 2
	}
	for i, disk := range o.disks {
		args = append(args, "-drive", fmt.Sprintf("if=none,id=disk%d,file=%s,format=qcow2,discard=unmap,cache=unsafe", i, disk),
			"-device", fmt.Sprintf("virtio-blk-pci,drive=disk%d,bootindex=%d", i, i+2))
	}
	if o.iso != "" {
		args = append(args, "-drive", "if=none,id=medium,media=cdrom,readonly=on,file="+o.iso,
			"-device", fmt.Sprintf("ide-cd,drive=medium,bootindex=%d", first))
	}
	if o.kernel != "" {
		args = append(args, "-kernel", o.kernel, "-initrd", o.initrd, "-append", o.args)
	}
	return args, nil
}

// prepareFirmware gives the machine a store of its own for the firmware's settings. Without keys in that store
// a firmware that could enforce Secure Boot lets everything pass, so the store for it has to be made first.
func (v machine) prepareFirmware(o options) error {
	if o.bios {
		return nil
	}
	from, to := firmware+"OVMF_VARS.4m.fd", v.path("vars.fd")
	if o.secure {
		cache, err := os.UserCacheDir()
		if err != nil {
			return err
		}
		from, to = filepath.Join(cache, "hale", "secure-vars.fd"), v.path("vars-secure.fd")
	}
	if _, err := os.Stat(to); err == nil {
		return nil
	}
	vars, err := os.ReadFile(from)
	if err != nil && o.secure {
		return fmt.Errorf("%w\nmake it once with virt-firmware from PyPI:\n  virt-fw-vars --enroll-redhat --secure-boot --input %sOVMF_VARS.4m.fd --output %s", err, firmware, from)
	}
	if err != nil {
		return err
	}
	return os.WriteFile(to, vars, 0o600)
}

// start runs the machine in the background. If this computer ever runs out of memory the kernel
// ends the machine first, not the person's own programs.
func (v machine) start(o options) error {
	if v.pid() != 0 {
		return errors.New("already running, stop it first")
	}
	if err := os.MkdirAll(v.dir, 0o700); err != nil {
		return err
	}
	for _, stale := range []string{"qmp.sock", "serial.sock", "serial.log"} {
		_ = os.Remove(v.path(stale))
	}
	if err := v.prepareFirmware(o); err != nil {
		return err
	}
	args, err := o.commandLine(v)
	if err != nil {
		return err
	}
	log, err := os.Create(v.path("qemu.log"))
	if err != nil {
		return err
	}
	defer log.Close()
	command := exec.Command("choom", append([]string{"-n", "1000", "--", "nice", "-n", "5", "qemu-system-x86_64"}, args...)...)
	command.Stdout, command.Stderr = log, log
	command.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := command.Start(); err != nil {
		return err
	}
	if err := os.WriteFile(v.path("pid"), []byte(strconv.Itoa(command.Process.Pid)), 0o600); err != nil {
		return err
	}
	ended := make(chan error, 1)
	go func() { ended <- command.Wait() }()
	for range 50 {
		select {
		case <-ended:
			text, _ := os.ReadFile(v.path("qemu.log"))
			_ = os.Remove(v.path("pid"))
			return fmt.Errorf("the machine did not start: %s", strings.TrimSpace(string(text)))
		case <-time.After(100 * time.Millisecond):
		}
		if m, err := dialMonitor(v.path("qmp.sock")); err == nil {
			return m.conn.Close()
		}
	}
	return errors.New("the machine does not answer")
}

// pid is the process of the running machine, or 0.
func (v machine) pid() int {
	text, err := os.ReadFile(v.path("pid"))
	if err != nil {
		return 0
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(text)))
	if err != nil {
		return 0
	}
	name, err := os.ReadFile(fmt.Sprintf("/proc/%d/cmdline", pid))
	if err != nil || !strings.Contains(string(name), v.path("qmp.sock")) {
		return 0
	}
	return pid
}

// stop asks for a clean shutdown when patience is given, then switches the machine off.
func (v machine) stop(patience time.Duration) error {
	pid := v.pid()
	if pid == 0 {
		return nil
	}
	if m, err := dialMonitor(v.path("qmp.sock")); err == nil {
		if patience > 0 {
			_, _ = m.do("system_powerdown", nil)
			for deadline := time.Now().Add(patience); time.Now().Before(deadline) && v.pid() != 0; {
				time.Sleep(250 * time.Millisecond)
			}
		}
		_, _ = m.do("quit", nil)
		_ = m.conn.Close()
	}
	for range 40 {
		if v.pid() == 0 {
			_ = os.Remove(v.path("pid"))
			return nil
		}
		time.Sleep(100 * time.Millisecond)
	}
	return syscall.Kill(pid, syscall.SIGKILL)
}
