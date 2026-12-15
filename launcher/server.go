package main

import (
	"bufio"
	"embed"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"log"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
)

//go:embed site solver-worker
var bundle embed.FS

var cardBoard = regexp.MustCompile(`^([2-9TJQKA][shdc]){3,5}$`)

const ranks = "AKQJT98765432"

type potSettings struct {
	StartingPot  int32 `json:"startingPot"`
	HeroStack    int32 `json:"heroStack"`
	VillainStack int32 `json:"villainStack"`
}

type request struct {
	Board                       string  `json:"board"`
	Target                      float64 `json:"target"`
	Iterations                  int     `json:"iterations"`
	ExploitabilityCheckInterval *uint64 `json:"exploitabilityCheckInterval"`
	Setup                       struct {
		PotSettings *potSettings                  `json:"potSettings"`
		Ranges      map[string]map[string]float64 `json:"ranges"`
		Bets        map[string][]float64          `json:"bets"`
		Raise       *float64                      `json:"raise"`
	} `json:"setup"`
}

type worker struct {
	id        uint64
	dir       string
	cmd       *exec.Cmd
	input     io.WriteCloser
	output    *bufio.Reader
	ready     bool
	paused    bool
	resumable bool
	cleanup   sync.Once
}

func (w *worker) close() {
	w.cleanup.Do(func() {
		w.input.Close()
		w.cmd.Process.Kill()
		w.cmd.Wait()
		os.RemoveAll(w.dir)
	})
}

func (w *worker) setPaused(paused bool) error {
	if w.paused == paused {
		return nil
	}
	signal := syscall.SIGCONT
	if paused {
		signal = syscall.SIGSTOP
	}
	if err := w.cmd.Process.Signal(signal); err != nil {
		return err
	}
	w.paused = paused
	return nil
}

type server struct {
	executable string
	mu         sync.Mutex
	active     *worker
	nextID     uint64
}

func writeError(w http.ResponseWriter, code int, message string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(map[string]string{"error": message})
}

func decode(w http.ResponseWriter, r *http.Request, value interface{}) error {
	d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 16384))
	d.DisallowUnknownFields()
	if err := d.Decode(value); err != nil {
		return err
	}
	if d.Decode(new(interface{})) != io.EOF {
		return fmt.Errorf("Expected one JSON object")
	}
	return nil
}

func handClass(hand string) bool {
	if len(hand) < 2 || len(hand) > 3 {
		return false
	}
	a, b := strings.IndexByte(ranks, hand[0]), strings.IndexByte(ranks, hand[1])
	return a >= 0 && b >= 0 && ((len(hand) == 2 && a == b) ||
		(len(hand) == 3 && a < b && (hand[2] == 's' || hand[2] == 'o')))
}

func number(value float64) string {
	return strconv.FormatFloat(value, 'g', -1, 64)
}

func (r request) options() ([]string, []string, error) {
	if !cardBoard.MatchString(r.Board) || r.Target < 0 || r.Iterations < 1 || r.Iterations > 10000 {
		return nil, nil, fmt.Errorf("Enter a valid board, target, and iteration limit")
	}
	if r.ExploitabilityCheckInterval != nil && *r.ExploitabilityCheckInterval == 0 {
		return nil, nil, fmt.Errorf("Enter a positive whole number for the exploitability check interval")
	}
	seen := make(map[string]bool)
	for i := 0; i < len(r.Board); i += 2 {
		card := r.Board[i : i+2]
		if seen[card] {
			return nil, nil, fmt.Errorf("Board cards must be distinct")
		}
		seen[card] = true
	}
	if len(r.Setup.Ranges) != 2 || len(r.Setup.Bets) != 2 {
		return nil, nil, fmt.Errorf("Set ranges and bet sizes for both players")
	}
	if p := r.Setup.PotSettings; p != nil {
		if p.StartingPot <= 0 || p.HeroStack <= 0 || p.VillainStack <= 0 ||
			int64(p.StartingPot)+int64(p.HeroStack)+int64(p.VillainStack) > 2147483647 {
			return nil, nil, fmt.Errorf("Invalid pot or stacks")
		}
	}
	var files, sizes []string
	for _, player := range []string{"hero", "villain"} {
		var csv strings.Builder
		csv.WriteString("hand,weight\n")
		positive := false
		for hand, weight := range r.Setup.Ranges[player] {
			if !handClass(hand) || weight < 0 || weight > 1 {
				return nil, nil, fmt.Errorf("Invalid %s range", player)
			}
			positive = positive || weight > 0
			fmt.Fprintf(&csv, "%s,%s\n", hand, number(weight))
		}
		if !positive {
			return nil, nil, fmt.Errorf("Set a %s range", player)
		}
		files = append(files, csv.String())
		bets, ok := r.Setup.Bets[player]
		if !ok || len(bets) > 3 {
			return nil, nil, fmt.Errorf("Use up to three %s bet sizes", player)
		}
		var formatted []string
		for _, bet := range bets {
			if bet <= 0 {
				return nil, nil, fmt.Errorf("Bet sizes must be positive")
			}
			formatted = append(formatted, number(bet))
		}
		sizes = append(sizes, strings.Join(formatted, ","))
	}
	raise := ""
	if r.Setup.Raise != nil {
		if *r.Setup.Raise <= 1 {
			return nil, nil, fmt.Errorf("Raise multiplier must be greater than 1")
		}
		raise = number(*r.Setup.Raise)
	}
	return files, append(sizes, raise), nil
}

func (s *server) start(req request, files, sizes []string) (*worker, error) {
	dir, err := os.MkdirTemp("", "turbofire-solve-")
	if err != nil {
		return nil, err
	}
	started := false
	defer func() {
		if !started {
			os.RemoveAll(dir)
		}
	}()
	args := []string{req.Board, "shared", strconv.Itoa(req.Iterations), "--worker"}
	for i, csv := range files {
		path := filepath.Join(dir, fmt.Sprintf("range-%d.csv", i))
		if err := os.WriteFile(path, []byte(csv), 0600); err != nil {
			return nil, err
		}
		args = append(args, path)
	}
	args = append(args, sizes...)
	args = append(args, number(req.Target), filepath.Join(dir, "stop"))
	if req.ExploitabilityCheckInterval != nil {
		args = append(args, strconv.FormatUint(*req.ExploitabilityCheckInterval, 10))
	}
	if p := req.Setup.PotSettings; p != nil {
		args = append(args, strconv.Itoa(int(p.StartingPot)), strconv.Itoa(int(p.HeroStack)), strconv.Itoa(int(p.VillainStack)))
	}
	cmd := exec.Command(s.executable, args...)
	cmd.Stderr = os.Stderr
	input, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	output, err := cmd.StdoutPipe()
	if err != nil {
		input.Close()
		return nil, err
	}
	if err := cmd.Start(); err != nil {
		input.Close()
		output.Close()
		return nil, err
	}
	started = true
	s.nextID++
	return &worker{id: s.nextID, dir: dir, cmd: cmd, input: input, output: bufio.NewReader(output)}, nil
}

func (s *server) train(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, 405, "Use POST")
		return
	}
	var req request
	if err := decode(w, r, &req); err != nil {
		writeError(w, 400, "Invalid solve input")
		return
	}
	files, sizes, err := req.options()
	if err != nil {
		writeError(w, 400, err.Error())
		return
	}
	s.mu.Lock()
	if s.active != nil && !s.active.ready {
		s.mu.Unlock()
		writeError(w, 409, "A solve is already running")
		return
	}
	if s.active != nil {
		s.active.close()
		s.active = nil
	}
	session, err := s.start(req, files, sizes)
	if err != nil {
		s.mu.Unlock()
		log.Println(err)
		writeError(w, 500, "Could not start the solver")
		return
	}
	s.active = session
	s.mu.Unlock()

	s.stream(w, r, session)
}

func (s *server) continueSolve(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, 405, "Use POST")
		return
	}
	var request struct {
		Session uint64 `json:"session"`
	}
	if err := decode(w, r, &request); err != nil {
		writeError(w, 400, "Invalid solve session")
		return
	}
	s.mu.Lock()
	session := s.active
	if session == nil || session.id != request.Session || !session.ready || !session.resumable {
		s.mu.Unlock()
		writeError(w, 409, "There is no finished solve to resume")
		return
	}
	if err := os.Remove(filepath.Join(session.dir, "stop")); err != nil && !os.IsNotExist(err) {
		s.mu.Unlock()
		writeError(w, 500, "Could not resume the solver")
		return
	}
	if _, err := fmt.Fprintln(session.input, "continue"); err != nil {
		session.close()
		s.active = nil
		s.mu.Unlock()
		writeError(w, 500, "Could not resume the solver")
		return
	}
	session.ready = false
	session.resumable = false
	s.mu.Unlock()

	s.stream(w, r, session)
}

func (s *server) stream(w http.ResponseWriter, r *http.Request, session *worker) {
	w.Header().Set("Content-Type", "application/x-ndjson")
	w.Header().Set("Cache-Control", "no-store")
	flush := w.(http.Flusher)
	enc := json.NewEncoder(w)
	enc.Encode(map[string]uint64{"session": session.id})
	flush.Flush()

	watch := make(chan struct{})
	cancelled := make(chan struct{})
	go func() {
		defer close(cancelled)
		select {
		case <-r.Context().Done():
			session.cmd.Process.Kill()
		case <-watch:
		}
	}()
	var final []byte
	var resumable bool
	for {
		line, err := session.output.ReadBytes('\n')
		if err != nil {
			break
		}
		var progress struct {
			Status    string `json:"status"`
			Resumable bool   `json:"resumable"`
		}
		if err := json.Unmarshal(line, &progress); err != nil || progress.Status != "training" {
			final = line
			resumable = progress.Resumable
			break
		}
		w.Write(line)
		flush.Flush()
	}
	close(watch)
	<-cancelled

	s.mu.Lock()
	discarded := s.active != session
	if !discarded {
		if final == nil || r.Context().Err() != nil || session.setPaused(false) != nil {
			session.close()
			s.active = nil
			final = nil
		} else {
			session.ready = true
			session.resumable = resumable
		}
	}
	s.mu.Unlock()

	switch {
	case discarded:
		enc.Encode(map[string]string{"status": "cancelled"})
	case final == nil:
		enc.Encode(map[string]string{"error": "Solve ended early. Check that the ranges contain compatible hands and that enough memory is available."})
	default:
		w.Write(final)
	}
	flush.Flush()
}

func (s *server) sessionRequest(w http.ResponseWriter, r *http.Request, action string) {
	if r.Method != http.MethodPost {
		writeError(w, 405, "Use POST")
		return
	}
	var request struct {
		Session uint64 `json:"session"`
		Path    []int  `json:"path"`
	}
	if err := decode(w, r, &request); err != nil || len(request.Path) > 24 {
		writeError(w, 400, "Invalid tree path")
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	session := s.active
	if session == nil || session.id != request.Session {
		writeError(w, 404, "Solve a board to open the tree")
		return
	}
	switch action {
	case "pause", "resume":
		if !session.ready {
			if err := session.setPaused(action == "pause"); err != nil {
				writeError(w, 500, "Could not "+action+" the solver")
				return
			}
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]bool{"paused": session.paused})
		return
	case "cancel":
		s.active = nil
		session.close()
		w.WriteHeader(204)
		return
	case "stop":
		if !session.ready {
			if err := os.WriteFile(filepath.Join(session.dir, "stop"), nil, 0600); err != nil {
				writeError(w, 500, "Could not stop the solver")
				return
			}
			if err := session.setPaused(false); err != nil {
				writeError(w, 500, "Could not stop the solver")
				return
			}
		}
		w.WriteHeader(204)
		return
	}
	if !session.ready {
		writeError(w, 409, "The solver is still training")
		return
	}
	var path strings.Builder
	for _, choice := range request.Path {
		fmt.Fprintf(&path, "%d ", choice)
	}
	if _, err := fmt.Fprintln(session.input, path.String()); err != nil {
		writeError(w, 500, "Could not open the branch")
		return
	}
	line, err := session.output.ReadBytes('\n')
	if err != nil {
		writeError(w, 500, "Could not open the branch")
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Write(line)
}

func main() {
	port := flag.Int("port", 8000, "local HTTP port")
	flag.Parse()
	if err := run(*port); err != nil {
		log.Fatal(err)
	}
}

func run(port int) error {
	dir, err := os.MkdirTemp("", "turbofire-app-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	executable := filepath.Join(dir, "solver")
	native, err := bundle.ReadFile("solver-worker")
	if err != nil {
		return err
	}
	if err := os.WriteFile(executable, native, 0700); err != nil {
		return err
	}
	site, err := fs.Sub(bundle, "site")
	if err != nil {
		return err
	}

	s := &server{executable: executable}
	mux := http.NewServeMux()
	mux.HandleFunc("/api/train", s.train)
	mux.HandleFunc("/api/continue", s.continueSolve)
	for _, action := range []string{"node", "pause", "resume", "cancel", "stop"} {
		action := action
		mux.HandleFunc("/api/"+action, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, action) })
	}
	mux.Handle("/", http.FileServer(http.FS(site)))
	address := fmt.Sprintf("127.0.0.1:%d", port)
	httpServer := &http.Server{Addr: address, Handler: mux}
	stopping := make(chan os.Signal, 1)
	signal.Notify(stopping, os.Interrupt, syscall.SIGTERM)
	defer signal.Stop(stopping)
	go func() {
		<-stopping
		httpServer.Close()
	}()
	log.Printf("Open http://%s", address)
	err = httpServer.ListenAndServe()
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.active != nil {
		s.active.close()
	}
	if err == http.ErrServerClosed {
		return nil
	}
	return err
}
