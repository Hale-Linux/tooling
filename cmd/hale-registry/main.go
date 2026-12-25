// Command hale-registry serves OCI image layouts read-only over the registry protocol, so that a
// virtual machine can install an image that was never published.
//
//	hale-registry [-listen 127.0.0.1:5000] [-rate MiB/s] [-files DIR] [NAME=LAYOUT...]
package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync/atomic"
	"time"
)

var (
	digestPattern    = regexp.MustCompile(`^sha256:[0-9a-f]{64}$`)
	signaturePattern = regexp.MustCompile(`^sha256-[0-9a-f]{64}\.sig$`)
)

// refName is the annotation that holds the tag of an image in a layout.
const refName = "org.opencontainers.image.ref.name"

type descriptor struct {
	MediaType   string            `json:"mediaType"`
	Digest      string            `json:"digest"`
	Annotations map[string]string `json:"annotations"`
}

// server answers for a fixed set of image layouts, keyed by repository name.
type server struct {
	images map[string]string
	files  string
	rate   int64 // bytes per second and request, 0: as fast as possible
	sent   atomic.Int64
}

func (s *server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Docker-Distribution-Api-Version", "registry/2.0")
	if s.files != "" && strings.HasPrefix(r.URL.Path, "/files/") {
		s.serveFile(w, r)
		return
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "read only", http.StatusMethodNotAllowed)
		return
	}
	path := strings.TrimPrefix(r.URL.Path, "/v2/")
	switch {
	case r.URL.Path == "/v2/" || r.URL.Path == "/v2":
		w.WriteHeader(http.StatusOK)
	case strings.Contains(path, "/manifests/"):
		name, ref, _ := strings.Cut(path, "/manifests/")
		s.serveManifest(w, r, name, ref)
	case strings.Contains(path, "/blobs/"):
		name, digest, _ := strings.Cut(path, "/blobs/")
		layout, ok := s.images[name]
		if !ok || !digestPattern.MatchString(digest) {
			http.NotFound(w, r)
			return
		}
		s.serveBlob(w, r, layout, digest, "application/octet-stream")
	case strings.HasSuffix(path, "/tags/list"):
		name := strings.TrimSuffix(path, "/tags/list")
		if _, ok := s.images[name]; !ok {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{"name": name, "tags": []string{"45"}})
	default:
		http.NotFound(w, r)
	}
}

// serveManifest answers for a digest, for the tag of a signature when the layout holds it, and for
// any other tag with the one image of the layout.
func (s *server) serveManifest(w http.ResponseWriter, r *http.Request, name, ref string) {
	layout, ok := s.images[name]
	if !ok {
		http.NotFound(w, r)
		return
	}
	mediaType := "application/vnd.oci.image.manifest.v1+json"
	if !digestPattern.MatchString(ref) {
		image, signatures, err := readIndex(layout)
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		if signaturePattern.MatchString(ref) {
			if image, ok = signatures[ref]; !ok {
				http.NotFound(w, r)
				return
			}
		}
		ref, mediaType = image.Digest, image.MediaType
	}
	s.serveBlob(w, r, layout, ref, mediaType)
}

func (s *server) serveBlob(w http.ResponseWriter, r *http.Request, layout, digest, mediaType string) {
	file, err := os.Open(filepath.Join(layout, "blobs", "sha256", strings.TrimPrefix(digest, "sha256:")))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer file.Close()
	w.Header().Set("Content-Type", mediaType)
	w.Header().Set("Docker-Content-Digest", digest)
	w.Header().Set("Etag", `"`+digest+`"`)
	http.ServeContent(&slowWriter{ResponseWriter: w, server: s}, r, "", time.Time{}, file)
}

// serveFile hands files to a test machine and takes files from it (PUT), inside one folder.
func (s *server) serveFile(w http.ResponseWriter, r *http.Request) {
	name := strings.TrimPrefix(r.URL.Path, "/files/")
	if !filepath.IsLocal(name) {
		http.Error(w, "bad name", http.StatusBadRequest)
		return
	}
	full := filepath.Join(s.files, name)
	if r.Method != http.MethodPut {
		http.ServeFile(w, r, full)
		return
	}
	if err := save(full, http.MaxBytesReader(w, r.Body, 1<<30)); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	w.WriteHeader(http.StatusCreated)
}

func save(path string, from io.Reader) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	file, err := os.Create(path)
	if err != nil {
		return err
	}
	_, err = io.Copy(file, from)
	return errors.Join(err, file.Close())
}

// slowWriter counts what was sent and holds the speed down when a slow connection is wanted.
type slowWriter struct {
	http.ResponseWriter
	server *server
}

func (w *slowWriter) Write(data []byte) (int, error) {
	n, err := w.ResponseWriter.Write(data)
	w.server.sent.Add(int64(n))
	if w.server.rate > 0 {
		time.Sleep(time.Duration(int64(n) * int64(time.Second) / w.server.rate))
	}
	return n, err
}

// readIndex finds the image of a layout and the signatures next to it, by their tags.
func readIndex(layout string) (image descriptor, signatures map[string]descriptor, err error) {
	raw, err := os.ReadFile(filepath.Join(layout, "index.json"))
	if err != nil {
		return image, nil, err
	}
	var index struct {
		Manifests []descriptor `json:"manifests"`
	}
	if err := json.Unmarshal(raw, &index); err != nil {
		return image, nil, fmt.Errorf("index.json: %w", err)
	}
	signatures, found := map[string]descriptor{}, 0
	for _, manifest := range index.Manifests {
		if !digestPattern.MatchString(manifest.Digest) {
			return image, nil, errors.New("index.json holds a wrong digest")
		}
		if tag := manifest.Annotations[refName]; signaturePattern.MatchString(tag) {
			signatures[tag] = manifest
			continue
		}
		image, found = manifest, found+1
	}
	if found != 1 {
		return image, nil, errors.New("index.json must name exactly one image")
	}
	return image, signatures, nil
}

func parseImages(args []string, files string) (map[string]string, error) {
	images := map[string]string{}
	for _, arg := range args {
		name, layout, ok := strings.Cut(arg, "=")
		if !ok || name == "" {
			return nil, fmt.Errorf("%q is not NAME=LAYOUT", arg)
		}
		if _, _, err := readIndex(layout); err != nil {
			return nil, fmt.Errorf("%s: %w", layout, err)
		}
		images[name] = layout
	}
	if len(images) == 0 && files == "" {
		return nil, errors.New("name an image, NAME=LAYOUT, or a folder with -files")
	}
	return images, nil
}

func main() {
	listen := flag.String("listen", "127.0.0.1:5000", "address to listen on")
	rate := flag.Int64("rate", 0, "limit each download to this many MiB per second")
	files := flag.String("files", "", "folder to share with the test machine under /files/, also for PUT")
	flag.Parse()
	images, err := parseImages(flag.Args(), *files)
	if err != nil {
		log.Fatalf("hale-registry: %v", err)
	}
	s := &server{images: images, files: *files, rate: *rate << 20}
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start, before := time.Now(), s.sent.Load()
		s.ServeHTTP(w, r)
		log.Printf("%s %s %s %d MiB %s", r.RemoteAddr, r.Method, r.URL.Path, (s.sent.Load()-before)>>20, time.Since(start).Round(time.Millisecond))
	})
	log.Printf("serving %d image(s) on http://%s", len(images), *listen)
	log.Fatal((&http.Server{Addr: *listen, Handler: handler, ReadHeaderTimeout: 10 * time.Second}).ListenAndServe())
}
