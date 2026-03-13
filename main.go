package main

import (
	_ "embed"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

//go:embed ui.html
var uiHTML []byte

const (
	configFile = "devbuddy.json"
	uiPrefix   = "/__devbuddy__"
)

// version is overridden at build time via: -ldflags="-X main.version=x.y.z"
var version = "0.1.0"

// Rule maps a URL prefix pattern to a local port.
type Rule struct {
	ID      string `json:"id"`
	Pattern string `json:"pattern"`
	Port    int    `json:"port"`
	Label   string `json:"label,omitempty"`
}

// Config is the persistent configuration.
type Config struct {
	ProxyPort int    `json:"proxy_port"`
	Rules     []Rule `json:"rules"`
}

var (
	cfg Config
	mu  sync.RWMutex
)

// pathCache maps previously-served paths to their target port.
// This enables multi-hop referer routing: when /@vite/client (served by :5173)
// itself fetches /src/App.jsx, the Referer is /@vite/client — no rule matches
// that path directly, but the cache tells us it was served by :5173.
var (
	pathCache   = map[string]int{}
	pathCacheMu sync.RWMutex
)

func cacheSet(path string, port int) {
	pathCacheMu.Lock()
	pathCache[path] = port
	pathCacheMu.Unlock()
}

func cacheLookup(path string) (int, bool) {
	pathCacheMu.RLock()
	port, ok := pathCache[path]
	pathCacheMu.RUnlock()
	return port, ok
}

func cacheClear() {
	pathCacheMu.Lock()
	pathCache = map[string]int{}
	pathCacheMu.Unlock()
}

// ── Config persistence ────────────────────────────────────────────────────────

func loadConfig() {
	data, err := os.ReadFile(configFile)
	if err != nil {
		cfg = Config{ProxyPort: 7000, Rules: []Rule{}}
		return
	}
	if err := json.Unmarshal(data, &cfg); err != nil {
		log.Printf("warn: could not parse %s: %v — using defaults", configFile, err)
		cfg = Config{ProxyPort: 7000, Rules: []Rule{}}
		return
	}
	if cfg.ProxyPort == 0 {
		cfg.ProxyPort = 7000
	}
	if cfg.Rules == nil {
		cfg.Rules = []Rule{}
	}
}

func saveConfig() error {
	mu.RLock()
	data, err := json.MarshalIndent(cfg, "", "  ")
	mu.RUnlock()
	if err != nil {
		return err
	}
	return os.WriteFile(configFile, data, 0644)
}

// ── Routing ───────────────────────────────────────────────────────────────────

// findRule returns the rule with the longest pattern that is a prefix of path.
func findRule(path string) *Rule {
	mu.RLock()
	rules := make([]Rule, len(cfg.Rules))
	copy(rules, cfg.Rules)
	mu.RUnlock()

	sort.Slice(rules, func(i, j int) bool {
		return len(rules[i].Pattern) > len(rules[j].Pattern)
	})
	for _, r := range rules {
		if strings.HasPrefix(path, r.Pattern) {
			rule := r
			return &rule
		}
	}
	return nil
}

// resolveRule finds the best rule for a request.
// It first tries a direct prefix match on the request path.
// If nothing matches (e.g. Vite asset paths like /@vite/client, /src/main.jsx),
// it falls back to the Referer header so assets are routed to the same port
// as the page that requested them. This makes multiple React apps work
// transparently without any per-project configuration.
func resolveRule(r *http.Request) (rule *Rule, viaSuffix string) {
	if rule = findRule(r.URL.Path); rule != nil {
		return rule, ""
	}

	// Referer fallback — covers browser asset fetches and HMR WebSocket upgrades.
	// We also check the path cache so multi-hop chains work:
	//   /login              → rule match          → :5173  (cached)
	//   /@vite/client       → referer=/login      → :5173  (cached)
	//   /src/App.jsx        → referer=/@vite/client → cache hit → :5173
	//   /node_modules/...   → referer=/src/App.jsx → cache hit → :5173
	if ref := r.Referer(); ref != "" {
		if refURL, err := url.Parse(ref); err == nil {
			if !strings.HasPrefix(refURL.Path, uiPrefix) {
				// Try a direct rule match on the referer path first
				if rule = findRule(refURL.Path); rule != nil {
					return rule, refURL.Path
				}
				// Fall back to the cache (handles depth > 1 chains)
				if port, ok := cacheLookup(refURL.Path); ok {
					return &Rule{Port: port}, refURL.Path
				}
			}
		}
	}

	return nil, ""
}

func proxyHandler(w http.ResponseWriter, r *http.Request) {
	rule, _ := resolveRule(r)
	if rule == nil {
		w.Header().Set("Content-Type", "text/plain")
		w.WriteHeader(http.StatusNotFound)
		mu.RLock()
		port := cfg.ProxyPort
		mu.RUnlock()
		fmt.Fprintf(w, "DevBuddy: no route matched %q\n\nAdd routes at http://localhost:%d%s/\n", r.URL.Path, port, uiPrefix)
		return
	}

	target, _ := url.Parse(fmt.Sprintf("http://localhost:%d", rule.Port))
	proxy := httputil.NewSingleHostReverseProxy(target)

	// Override the director so the Host header matches the target.
	// Without this, services like Vite reject requests because they see
	// the proxy port (e.g. 7000) instead of their own port (e.g. 5173).
	orig := proxy.Director
	proxy.Director = func(req *http.Request) {
		orig(req)
		req.Host = target.Host

		// Rewrite the Origin header so backend CORS checks pass.
		// Without this, Origin is "http://localhost:7000" (proxy port) and the
		// backend rejects it because it only allows its own port or the frontend port.
		if origin := req.Header.Get("Origin"); origin != "" {
			if originURL, err := url.Parse(origin); err == nil {
				originURL.Host = target.Host
				req.Header.Set("Origin", originURL.String())
			}
		}

		// Same for Referer request header (distinct from the routing Referer logic).
		if ref := req.Header.Get("Referer"); ref != "" {
			if refURL, err := url.Parse(ref); err == nil {
				refURL.Host = target.Host
				req.Header.Set("Referer", refURL.String())
			}
		}
	}

	// Remember which port served this path so deeper referer chains resolve correctly.
	cacheSet(r.URL.Path, rule.Port)

	// Rewrite absolute Location headers in responses so login redirects and
	// other 3xx responses stay inside the proxy instead of escaping to the
	// backend port directly (e.g. Location: http://localhost:8080/dashboard
	// becomes http://localhost:7000/dashboard).
	mu.RLock()
	proxyPort := cfg.ProxyPort
	mu.RUnlock()
	proxy.ModifyResponse = func(res *http.Response) error {
		if loc := res.Header.Get("Location"); loc != "" {
			if locURL, err := url.Parse(loc); err == nil && locURL.Host != "" {
				locURL.Host = fmt.Sprintf("localhost:%d", proxyPort)
				res.Header.Set("Location", locURL.String())
			}
		}
		return nil
	}

	proxy.ErrorHandler = func(w http.ResponseWriter, r *http.Request, err error) {
		http.Error(w, fmt.Sprintf("DevBuddy: upstream error on port %d: %v", rule.Port, err), http.StatusBadGateway)
	}
	proxy.ServeHTTP(w, r)
}

// ── API handlers ──────────────────────────────────────────────────────────────

func apiRules(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	switch r.Method {
	case http.MethodGet:
		mu.RLock()
		_ = json.NewEncoder(w).Encode(cfg.Rules)
		mu.RUnlock()

	case http.MethodPost:
		var rule Rule
		if err := json.NewDecoder(r.Body).Decode(&rule); err != nil {
			http.Error(w, "invalid JSON: "+err.Error(), http.StatusBadRequest)
			return
		}
		rule.Pattern = strings.TrimSpace(rule.Pattern)
		if rule.Pattern == "" {
			http.Error(w, "pattern is required", http.StatusBadRequest)
			return
		}
		if !strings.HasPrefix(rule.Pattern, "/") {
			rule.Pattern = "/" + rule.Pattern
		}
		if rule.Port < 1 || rule.Port > 65535 {
			http.Error(w, "port must be between 1 and 65535", http.StatusBadRequest)
			return
		}
		rule.ID = strconv.FormatInt(time.Now().UnixNano(), 36)

		mu.Lock()
		cfg.Rules = append(cfg.Rules, rule)
		mu.Unlock()
		cacheClear()

		if err := saveConfig(); err != nil {
			log.Printf("error saving config: %v", err)
		}
		w.WriteHeader(http.StatusCreated)
		_ = json.NewEncoder(w).Encode(rule)

	default:
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func apiDeleteRule(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodDelete {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	id := strings.TrimPrefix(r.URL.Path, uiPrefix+"/api/rules/")

	mu.Lock()
	newRules := make([]Rule, 0, len(cfg.Rules))
	found := false
	for _, rule := range cfg.Rules {
		if rule.ID == id {
			found = true
		} else {
			newRules = append(newRules, rule)
		}
	}
	cfg.Rules = newRules
	mu.Unlock()

	if !found {
		http.Error(w, "rule not found", http.StatusNotFound)
		return
	}
	cacheClear()
	if err := saveConfig(); err != nil {
		log.Printf("error saving config: %v", err)
	}
	w.WriteHeader(http.StatusNoContent)
}

func apiConfig(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	mu.RLock()
	_ = json.NewEncoder(w).Encode(map[string]any{
		"proxy_port": cfg.ProxyPort,
		"version":    version,
	})
	mu.RUnlock()
}

// ── Logging middleware ────────────────────────────────────────────────────────

// statusRecorder wraps ResponseWriter to capture the status code for logging.
type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (sr *statusRecorder) WriteHeader(code int) {
	sr.status = code
	sr.ResponseWriter.WriteHeader(code)
}

func loggingHandler(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		rec := &statusRecorder{ResponseWriter: w, status: 200}
		next.ServeHTTP(rec, r)

		if strings.HasPrefix(r.URL.Path, uiPrefix) {
			return
		}

		rule, viaReferer := resolveRule(r)
		dest := "no match"
		if rule != nil {
			dest = fmt.Sprintf("-> :%d", rule.Port)
			if viaReferer != "" {
				dest += fmt.Sprintf(" (via %s)", viaReferer)
			}
		}
		if rec.status >= 300 && rec.status < 400 {
			log.Printf("%s %s  %s  [%d] (redirect)", r.Method, r.URL.Path, dest, rec.status)
		} else {
			log.Printf("%s %s  %s  [%d]", r.Method, r.URL.Path, dest, rec.status)
		}
	})
}

// ── Main handler ──────────────────────────────────────────────────────────────

func mainHandler(w http.ResponseWriter, r *http.Request) {
	// Reserved namespace for DevBuddy UI and API
	if strings.HasPrefix(r.URL.Path, uiPrefix) {
		subpath := strings.TrimPrefix(r.URL.Path, uiPrefix)
		switch {
		case subpath == "":
			http.Redirect(w, r, uiPrefix+"/", http.StatusMovedPermanently)
		case subpath == "/" || subpath == "/index.html":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write(uiHTML)
		case subpath == "/api/rules":
			apiRules(w, r)
		case strings.HasPrefix(subpath, "/api/rules/"):
			apiDeleteRule(w, r)
		case subpath == "/api/config":
			apiConfig(w, r)
		default:
			http.NotFound(w, r)
		}
		return
	}

	proxyHandler(w, r)
}

// ── Entry point ───────────────────────────────────────────────────────────────

func main() {
	portFlag := flag.Int("port", 0, "proxy port (overrides config)")
	flag.Parse()

	loadConfig()

	if *portFlag > 0 {
		cfg.ProxyPort = *portFlag
	}

	addr := fmt.Sprintf(":%d", cfg.ProxyPort)

	fmt.Printf("DevBuddy v%s\n", version)
	fmt.Printf("  Proxy  → http://localhost%s\n", addr)
	fmt.Printf("  Web UI → http://localhost%s%s/\n", addr, uiPrefix)
	fmt.Printf("  Config → %s\n\n", configFile)

	log.Fatal(http.ListenAndServe(addr, loggingHandler(http.HandlerFunc(mainHandler))))
}
