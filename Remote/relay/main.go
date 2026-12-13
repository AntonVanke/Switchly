package main

import (
	"crypto/subtle"
	"io/fs"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"path"
	"regexp"
	"strconv"
	"strings"
	"time"
)

func env(key, fallback string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return fallback
}

func originFor(host string) string {
	u, err := url.Parse("https://" + host)
	if err != nil || u.Hostname() == "" || u.Host != host || u.User != nil || strings.ContainsAny(host, "';") {
		return ""
	}
	if u.Hostname() == "localhost" || net.ParseIP(u.Hostname()).IsLoopback() {
		return "http://" + host
	}
	return u.String()
}

var hashedAsset = regexp.MustCompile("^assets/[^/]+-[a-zA-Z0-9_-]{8}\\.[a-zA-Z0-9]+$")

func routes(public fs.FS, origin, macToken string, hub *relay) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		w.Write([]byte("ok\n"))
	})
	mux.HandleFunc("GET /ws", func(w http.ResponseWriter, r *http.Request) {
		origins := r.Header.Values("Origin")
		if len(origins) > 0 && (len(origins) != 1 || origins[0] != origin) {
			http.Error(w, "invalid origin", http.StatusForbidden)
			return
		}
		authorized := macToken == "" || subtle.ConstantTimeCompare(
			[]byte(r.Header.Get("Authorization")), []byte("Bearer "+macToken)) == 1
		hub.connect(w, r, authorized)
	})
	ws := "ws" + strings.TrimPrefix(origin, "http")
	csp := "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; " +
		"connect-src 'self' " + ws + "; img-src 'self' blob: data:; media-src 'self' blob:; " +
		"frame-ancestors 'none'; object-src 'none'; base-uri 'none'; form-action 'self'"
	mux.HandleFunc("GET /", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/preview.html" {
			w.Header().Set("Content-Security-Policy", "sandbox allow-scripts; frame-ancestors "+origin+"; "+
				"default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; "+
				"font-src data:; media-src data: blob:; base-uri 'none'; form-action 'none'; connect-src 'none'")
		} else {
			w.Header().Set("Content-Security-Policy", csp)
			w.Header().Set("X-Frame-Options", "DENY")
		}
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("Cache-Control", "no-cache")
		name := strings.TrimPrefix(r.URL.Path, "/")
		if name == "" || (path.Ext(name) == "" && strings.Contains(r.Header.Get("Accept"), "text/html")) {
			name = "index.html"
		}
		info, err := fs.Stat(public, name)
		if err != nil || !info.Mode().IsRegular() || strings.HasPrefix(name, ".") || strings.Contains(name, "/.") {
			http.NotFound(w, r)
			return
		}
		if hashedAsset.MatchString(name) {
			w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
		}
		http.ServeFileFS(w, r, public, name)
	})
	return mux
}

func main() {
	address := env("SWITCHLY_ADDR", "127.0.0.1:8080")
	origin := originFor(env("SWITCHLY_DOMAIN", address))
	if origin == "" {
		log.Fatal("Set SWITCHLY_DOMAIN to the public hostname without a scheme or path")
	}
	limit, err := strconv.ParseInt(env("SWITCHLY_MAX_CONNECTIONS", "1024"), 10, 32)
	if err != nil || limit < 2 {
		log.Fatal("SWITCHLY_MAX_CONNECTIONS must be an integer of at least 2")
	}
	server := &http.Server{
		Addr: address, Handler: routes(os.DirFS(env("SWITCHLY_PUBLIC", "./public")), origin, os.Getenv("SWITCHLY_MAC_TOKEN"), newRelay(int(limit))),
		ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second,
		WriteTimeout: 30 * time.Second, IdleTimeout: time.Minute, MaxHeaderBytes: 16 << 10,
	}
	log.Print("Switchly relay listening on ", address)
	log.Fatal(server.ListenAndServe())
}
