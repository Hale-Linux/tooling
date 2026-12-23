package main

import (
	"fmt"
	"strings"
)

// key is one key of the keyboard, by its QEMU name, with the modifiers that are held.
type key struct {
	code string
	mods []string
}

var modifiers = map[string]string{
	"ctrl": "ctrl", "alt": "alt", "shift": "shift", "meta": "meta_l", "super": "meta_l", "altgr": "alt_r",
}

var named = map[string]string{
	"enter": "ret", "return": "ret", "escape": "esc", "space": "spc", "del": "delete", "pageup": "pgup",
	"pagedown": "pgdn", "bksp": "backspace", "meta": "meta_l", "super": "meta_l",
}

// layouts say where a character sits. "S" means with Shift, "G" with AltGr.
var layouts = map[string]map[rune]string{
	"us": {
		' ': "spc", '-': "minus", '=': "equal", '[': "bracket_left", ']': "bracket_right", ';': "semicolon",
		'\'': "apostrophe", '`': "grave_accent", '\\': "backslash", ',': "comma", '.': "dot", '/': "slash",
		'!': "S1", '@': "S2", '#': "S3", '$': "S4", '%': "S5", '^': "S6", '&': "S7", '*': "S8", '(': "S9", ')': "S0",
		'_': "Sminus", '+': "Sequal", '{': "Sbracket_left", '}': "Sbracket_right", ':': "Ssemicolon",
		'"': "Sapostrophe", '~': "Sgrave_accent", '|': "Sbackslash", '<': "Scomma", '>': "Sdot", '?': "Sslash",
		'\n': "ret", '\t': "tab",
	},
	"tr": {
		' ': "spc", 'ı': "i", 'i': "apostrophe", 'I': "Si", 'İ': "Sapostrophe", 'ğ': "bracket_left", 'Ğ': "Sbracket_left",
		'ü': "bracket_right", 'Ü': "Sbracket_right", 'ş': "semicolon", 'Ş': "Ssemicolon", 'ö': "comma", 'Ö': "Scomma",
		'ç': "dot", 'Ç': "Sdot", '.': "slash", ':': "Sslash", ',': "backslash", ';': "Sbackslash", '*': "minus",
		'?': "Sminus", '-': "equal", '_': "Sequal", '"': "grave_accent", '!': "S1", '\'': "S2", '+': "S4", '%': "S5",
		'&': "S6", '/': "S7", '(': "S8", ')': "S9", '=': "S0", '@': "Gq", '#': "G3", '$': "G4", '\\': "Gminus",
		'|': "Gequal", '~': "Gbracket_right", '<': "less", '>': "Sless", '\n': "ret", '\t': "tab",
	},
}

// parseChord reads "ctrl+alt+shift+esc" or a single key such as "a" or "f2".
func parseChord(text string) (key, error) {
	parts := strings.Split(strings.ToLower(text), "+")
	var k key
	for _, part := range parts[:len(parts)-1] {
		mod, ok := modifiers[part]
		if !ok {
			return key{}, fmt.Errorf("%q is not a modifier", part)
		}
		k.mods = append(k.mods, mod)
	}
	k.code = parts[len(parts)-1]
	if name, ok := named[k.code]; ok {
		k.code = name
	}
	if k.code == "" {
		return key{}, fmt.Errorf("no key in %q", text)
	}
	return k, nil
}

// typeKeys turns text into key presses on the given keyboard layout.
func typeKeys(text, layout string) ([]key, error) {
	table, ok := layouts[layout]
	if !ok {
		return nil, fmt.Errorf("unknown layout %q", layout)
	}
	var keys []key
	for _, r := range text {
		k := key{}
		place, found := table[r]
		switch {
		case found:
			if len(place) > 1 && place[0] == 'S' {
				k.mods, place = []string{"shift"}, place[1:]
			} else if len(place) > 1 && place[0] == 'G' {
				k.mods, place = []string{"alt_r"}, place[1:]
			}
			k.code = place
		case r >= 'a' && r <= 'z', r >= '0' && r <= '9':
			k.code = string(r)
		case r >= 'A' && r <= 'Z':
			k.code, k.mods = strings.ToLower(string(r)), []string{"shift"}
		default:
			return nil, fmt.Errorf("the %s layout has no key for %q", layout, r)
		}
		keys = append(keys, k)
	}
	return keys, nil
}
