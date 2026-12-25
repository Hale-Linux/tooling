package main

import (
	"crypto/sha256"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

var signatureTag = "sha256-" + strings.Repeat("a", 64) + ".sig"

// writeLayout makes an image layout with a manifest, its signature and one layer and returns the digests
// of the manifest and the layer.
func writeLayout(t *testing.T) (dir, manifest, layer string) {
	t.Helper()
	dir = t.TempDir()
	blobs := filepath.Join(dir, "blobs", "sha256")
	if err := os.MkdirAll(blobs, 0o755); err != nil {
		t.Fatal(err)
	}
	put := func(data string) string {
		sum := fmt.Sprintf("%x", sha256.Sum256([]byte(data)))
		if err := os.WriteFile(filepath.Join(blobs, sum), []byte(data), 0o644); err != nil {
			t.Fatal(err)
		}
		return "sha256:" + sum
	}
	layer = put("layer data")
	manifest = put(`{"schemaVersion":2}`)
	kind := "application/vnd.oci.image.manifest.v1+json"
	index := fmt.Sprintf(`{"manifests":[{"mediaType":%q,"digest":%q,"annotations":{%q:%q}},{"mediaType":%q,"digest":%q}]}`,
		kind, put("signature"), refName, signatureTag, kind, manifest)
	if err := os.WriteFile(filepath.Join(dir, "index.json"), []byte(index), 0o644); err != nil {
		t.Fatal(err)
	}
	return dir, manifest, layer
}

func ask(t *testing.T, s *server, method, path string, header ...string) (*http.Response, string) {
	t.Helper()
	r := httptest.NewRequest(method, path, strings.NewReader("sent by the guest"))
	for i := 0; i+1 < len(header); i += 2 {
		r.Header.Set(header[i], header[i+1])
	}
	w := httptest.NewRecorder()
	s.ServeHTTP(w, r)
	body, err := io.ReadAll(w.Result().Body)
	if err != nil {
		t.Fatal(err)
	}
	return w.Result(), string(body)
}

func TestRegistry(t *testing.T) {
	layout, manifest, layer := writeLayout(t)
	outside := filepath.Join(t.TempDir(), "secret")
	if err := os.WriteFile(outside, []byte("secret"), 0o644); err != nil {
		t.Fatal(err)
	}
	s := &server{images: map[string]string{"hale-linux/hale": layout}, files: t.TempDir()}
	for _, c := range []struct {
		name, method, path string
		header             []string
		status             int
		body               string
	}{
		{"version check", "GET", "/v2/", nil, 200, ""},
		{"manifest by tag", "GET", "/v2/hale-linux/hale/manifests/45", nil, 200, `{"schemaVersion":2}`},
		{"manifest by digest", "GET", "/v2/hale-linux/hale/manifests/" + manifest, nil, 200, `{"schemaVersion":2}`},
		{"signature", "GET", "/v2/hale-linux/hale/manifests/" + signatureTag, nil, 200, "signature"},
		{"signature that is not there", "GET", "/v2/hale-linux/hale/manifests/sha256-" + strings.Repeat("b", 64) + ".sig", nil, 404, ""},
		{"layer", "GET", "/v2/hale-linux/hale/blobs/" + layer, nil, 200, "layer data"},
		{"part of a layer", "GET", "/v2/hale-linux/hale/blobs/" + layer, []string{"Range", "bytes=6-"}, 206, "data"},
		{"other image", "GET", "/v2/other/manifests/45", nil, 404, ""},
		{"path in place of a digest", "GET", "/v2/hale-linux/hale/blobs/../../index.json", nil, 404, ""},
		{"upload to the registry", "POST", "/v2/hale-linux/hale/blobs/uploads/", nil, 405, ""},
		{"file outside the shared folder", "GET", "/files/../" + filepath.Base(outside), nil, 400, ""},
		{"file from the guest", "PUT", "/files/logs/a.txt", nil, 201, ""},
		{"the same file back", "GET", "/files/logs/a.txt", nil, 200, "sent by the guest"},
	} {
		t.Run(c.name, func(t *testing.T) {
			res, body := ask(t, s, c.method, c.path, c.header...)
			if res.StatusCode != c.status || (c.body != "" && body != c.body) {
				t.Fatalf("got %d %q, want %d %q", res.StatusCode, body, c.status, c.body)
			}
		})
	}
	res, _ := ask(t, s, "HEAD", "/v2/hale-linux/hale/manifests/45")
	if got := res.Header.Get("Docker-Content-Digest"); got != manifest {
		t.Fatalf("digest header %q, want %q", got, manifest)
	}
}

func TestParseImages(t *testing.T) {
	layout, _, _ := writeLayout(t)
	for _, args := range [][]string{nil, {"hale"}, {"=" + layout}, {"hale=/nowhere"}} {
		if _, err := parseImages(args, ""); err == nil {
			t.Errorf("%q was accepted", args)
		}
	}
	if images, err := parseImages([]string{"hale=" + layout}, ""); err != nil || images["hale"] != layout {
		t.Fatalf("got %v, %v", images, err)
	}
	if _, err := parseImages(nil, t.TempDir()); err != nil {
		t.Errorf("a folder alone was refused: %v", err)
	}
}
