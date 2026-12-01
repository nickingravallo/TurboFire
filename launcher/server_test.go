package main

import (
	"encoding/json"
	"math"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func testServer(t *testing.T) *server {
	t.Helper()
	native, err := bundle.ReadFile("solver-worker")
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "solver")
	if err := os.WriteFile(path, native, 0700); err != nil {
		t.Fatal(err)
	}
	s := &server{executable: path}
	t.Cleanup(func() {
		if s.active != nil {
			s.active.close()
		}
	})
	return s
}

func call(t *testing.T, handler http.HandlerFunc, body string) *httptest.ResponseRecorder {
	t.Helper()
	res := httptest.NewRecorder()
	handler(res, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(body)))
	if res.Code >= 400 {
		t.Fatalf("HTTP %d: %s", res.Code, res.Body.String())
	}
	return res
}

const solveWithRunout = `{"board":"2s7sJsAsKh","target":0,"iterations":2,"setup":{
    "ranges":{"hero":{"AA":1},"villain":{"KK":1}},
    "bets":{"hero":[0.5],"villain":[0.75]},"raise":2.5}}`

func TestEnteredRunoutKeepsAllFutureDeals(t *testing.T) {
	t.Setenv("TURBOFIRE_THREADS", "4")
	s := testServer(t)
	stream := call(t, s.train, solveWithRunout)
	lines := strings.Split(strings.TrimSpace(stream.Body.String()), "\n")
	type updateMessage struct {
		Iteration      int
		Status         string
		Exploitability float64
		CPUPercent     *float64
		RamBytes       *uint64
		Activity       *struct {
			Phase string
			Pool  *struct {
				State     string
				Jobs      int
				Completed int
				Workers   []struct {
					Job       int
					Completed int
				}
			}
		}
	}
	var progress []updateMessage
	for _, line := range lines[1:] {
		var update updateMessage
		if err := json.Unmarshal([]byte(line), &update); err != nil {
			t.Fatal(err)
		}
		if update.Iteration > 0 {
			progress = append(progress, update)
		}
	}
	if len(progress) != 2 || progress[0].Status != "training" ||
		progress[0].Exploitability <= 0 || progress[0].CPUPercent == nil ||
		progress[1].Status != "limit" {
		t.Fatalf("Unexpected progress: %s", stream.Body.String())
	}
	activity := progress[1].Activity
	if progress[0].Activity != nil || activity == nil || activity.Phase != "finished" || activity.Pool == nil {
		t.Fatalf("Unexpected worker samples: %s", stream.Body.String())
	}
	pool := activity.Pool
	if pool.State != "idle" || len(pool.Workers) != 4 || pool.Jobs == 0 || pool.Completed != pool.Jobs {
		t.Fatalf("Unexpected final pool state: %+v", pool)
	}
	completed := 0
	for _, worker := range pool.Workers {
		if worker.Job != 0 {
			t.Fatal("Worker still has an active job after the solve")
		}
		completed += worker.Completed
	}
	if completed != pool.Completed {
		t.Fatal("Worker totals do not match completed pool jobs")
	}

	view := func(path string) struct {
		Kind    string
		Player  int
		Cards   []int
		Ranges  [][][]float64
		Actions []struct {
			Label string
			Chips int
		}
	} {
		t.Helper()
		var node struct {
			Kind    string
			Player  int
			Cards   []int
			Ranges  [][][]float64
			Actions []struct {
				Label string
				Chips int
			}
		}
		body := `{"session":1,"path":[` + path + `]}`
		res := call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, false) }, body)
		if err := json.Unmarshal(res.Body.Bytes(), &node); err != nil {
			t.Fatal(err)
		}
		return node
	}

	flop := view("")
	if flop.Kind != "action" || flop.Player != 0 || len(flop.Actions) != 2 ||
		len(flop.Ranges[0]) != 169 || len(flop.Ranges[0][0]) != 3 {
		t.Fatal("Expected a flop action node with a full action-split range")
	}
	if flop.Ranges[0][0][0] != 1 || flop.Ranges[1][14][0] != 1 {
		t.Fatal("Entered runout cards blocked flop range combos")
	}
	if node := view("0"); len(node.Actions) != 2 || node.Actions[1].Chips != 30 {
		t.Fatal("Expected the villain's bet size after a check")
	}
	if node := view("1"); len(node.Actions) != 3 || node.Actions[0].Label != "Call" {
		t.Fatal("Expected a different branch after a bet")
	}
	checkDeal := func(path string, board ...int) {
		t.Helper()
		node := view(path)
		seen := make(map[int]bool)
		for _, card := range board {
			seen[card] = true
		}
		if node.Kind != "deal" || len(node.Cards) != 52-len(seen) {
			t.Fatalf("Expected all future deals at %s, got %v", path, node.Cards)
		}
		for _, card := range node.Cards {
			if card < 0 || card >= 52 || seen[card] {
				t.Fatalf("Unexpected card %d at %s", card, path)
			}
			seen[card] = true
		}
	}
	checkDeal("0,0", 0, 5, 9)
	checkDeal("0,0,12,0,0", 0, 5, 9, 12)
	checkDeal("0,0,39,0,0", 0, 5, 9, 39)
	if view("0,0,12,0,0,24").Kind != "action" || view("0,0,12,0,0,24,0,0").Kind != "showdown" {
		t.Fatal("Expected river actions followed by showdown on the entered runout")
	}
	if view("0,0,39,0,0,10,0,0").Kind != "showdown" {
		t.Fatal("Expected showdown on an alternate runout")
	}
}

type stopOnFlush struct {
	*httptest.ResponseRecorder
	stop func()
}

func (w stopOnFlush) Flush() {
	w.ResponseRecorder.Flush()
	if w.stop != nil {
		w.stop()
	}
}

func TestStopKeepsTrainedTree(t *testing.T) {
	s := testServer(t)
	response := httptest.NewRecorder()
	stopped := false
	w := stopOnFlush{response, func() {
		if stopped {
			return
		}
		stopped = true
		stop := call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, true) }, `{"session":1}`)
		if stop.Code != 204 {
			t.Fatal("Stop was rejected")
		}
	}}
	s.train(w, httptest.NewRequest(http.MethodPost, "/api/train", strings.NewReader(solveWithRunout)))
	if !strings.Contains(response.Body.String(), `"status":"stopped"`) {
		t.Fatalf("Expected a completed iteration after stopping: %s", response.Body.String())
	}
	call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, false) }, `{"session":1,"path":[]}`)
}

func TestSamplingThresholdChangesCheckCadence(t *testing.T) {
	t.Setenv("TURBOFIRE_THREADS", "4")
	s := testServer(t)
	input := `{"board":"2s7sJs","target":0,"iterations":6,"samplingThreshold":1000,"setup":{
		"ranges":{"hero":{"AA":1},"villain":{"KK":1}},
		"bets":{"hero":[2],"villain":[2]},"raise":null}}`
	stream := call(t, s.train, input)
	var measured []int
	var final string
	for _, line := range strings.Split(strings.TrimSpace(stream.Body.String()), "\n") {
		var update struct {
			Iteration int
			Status    string
		}
		if err := json.Unmarshal([]byte(line), &update); err != nil {
			t.Fatal(err)
		}
		if update.Iteration > 0 {
			measured = append(measured, update.Iteration)
			final = update.Status
		}
	}
	if len(measured) != 3 || measured[0] != 1 || measured[1] != 5 || measured[2] != 6 || final != "limit" {
		t.Fatalf("Expected an exact initial, periodic, and final check: %s", stream.Body.String())
	}
	call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, false) }, `{"session":1,"path":[]}`)
}

func TestRareActionCutoffKeepsCallRunouts(t *testing.T) {
	t.Setenv("TURBOFIRE_THREADS", "4")
	s := testServer(t)
	input := `{"board":"6cJd7s","target":0,"iterations":3,"rareActionCutoff":2,"setup":{
		"ranges":{"hero":{"AA":1},"villain":{"KK":1}},
		"bets":{"hero":[2],"villain":[2]},"raise":null}}`
	stream := call(t, s.train, input)
	if !strings.Contains(stream.Body.String(), `"iteration":3`) || !strings.Contains(stream.Body.String(), `"status":"limit"`) {
		t.Fatalf("Expected the worker to accept a cutoff with chance sampling disabled: %s", stream.Body.String())
	}
	type node struct {
		Kind   string
		Cards  []int
		Ranges [][][]float64
	}
	view := func(path string) node {
		t.Helper()
		res := call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, false) },
			`{"session":1,"path":[`+path+`]}`)
		var result node
		if err := json.Unmarshal(res.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	for _, example := range []struct {
		path   string
		player int
		hand   int
	}{{"0,1", 0, 0}, {"1", 1, 14}} {
		before := view(example.path).Ranges[example.player][example.hand]
		call := view(example.path + ",0")
		if call.Kind != "deal" || len(call.Cards) != 49 {
			t.Fatalf("Expected all turn cards after calling from path %s", example.path)
		}
		if len(before) < 2 || math.Abs(call.Ranges[example.player][example.hand][0]-before[0]*before[1]) > 1e-7 {
			t.Fatalf("Expected the call range to preserve combo weights for player %d", example.player)
		}
	}
}
