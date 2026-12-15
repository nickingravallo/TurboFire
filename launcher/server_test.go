package main

import (
	"encoding/json"
	"math"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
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
	input := strings.Replace(solveWithRunout, `"iterations":2`, `"iterations":2,"exploitabilityCheckInterval":1`, 1)
	stream := call(t, s.train, input)
	lines := strings.Split(strings.TrimSpace(stream.Body.String()), "\n")
	type updateMessage struct {
		Iteration      int
		Status         string
		Exploitability *float64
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
		if update.Exploitability != nil {
			progress = append(progress, update)
		}
	}
	if len(progress) != 2 || progress[0].Status != "training" ||
		*progress[0].Exploitability <= 0 || progress[0].CPUPercent == nil ||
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
		res := call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, "node") }, body)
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

func TestFinishAndResumeKeepsTrainedTree(t *testing.T) {
	t.Setenv("TURBOFIRE_THREADS", "1")
	s := testServer(t)
	const input = `{"board":"2s7sJs","target":0,"iterations":4,"setup":{
		"ranges":{"hero":{"AA":1},"villain":{"KK":1}},
		"bets":{"hero":[2],"villain":[2]},"raise":null}}`
	const session = `{"session":1}`
	response := httptest.NewRecorder()
	stopped := false
	w := stopOnFlush{response, func() {
		if stopped {
			return
		}
		stopped = true
		pause := call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, "pause") }, session)
		if strings.TrimSpace(pause.Body.String()) != `{"paused":true}` {
			t.Fatal("Could not pause before finishing")
		}
		stop := call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, "stop") }, session)
		if stop.Code != 204 {
			t.Fatal("Stop was rejected")
		}
	}}
	s.train(w, httptest.NewRequest(http.MethodPost, "/api/train", strings.NewReader(input)))
	if !strings.Contains(response.Body.String(), `"status":"stopped","iteration":1`) ||
		!strings.Contains(response.Body.String(), `"resumable":true`) {
		t.Fatalf("Expected a resumable solve after one iteration: %s", response.Body.String())
	}
	node := func(s *server) string {
		t.Helper()
		return call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, "node") }, session).Body.String()
	}
	partial := node(s)
	resumed := call(t, s.continueSolve, session).Body.String()
	if !strings.HasPrefix(resumed, "{\"session\":1}\n{\"status\":\"training\",\"iteration\":2}") ||
		!strings.Contains(resumed, `"status":"limit","iteration":4`) {
		t.Fatalf("Expected the same session to continue through iteration four: %s", resumed)
	}
	completed := node(s)
	if completed == partial {
		t.Fatal("Resuming did not update the solution")
	}
	uninterrupted := testServer(t)
	call(t, uninterrupted.train, input)
	if completed != node(uninterrupted) {
		t.Fatal("Resuming produced a different solution from uninterrupted training")
	}
	finished := httptest.NewRecorder()
	s.continueSolve(finished, httptest.NewRequest(http.MethodPost, "/api/continue", strings.NewReader(session)))
	if finished.Code != http.StatusConflict {
		t.Fatalf("An exhausted solve accepted another resume: HTTP %d", finished.Code)
	}
}

func TestPauseResumeAndRestartSolve(t *testing.T) {
	s := testServer(t)
	control := func(action string) *httptest.ResponseRecorder {
		t.Helper()
		return call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, action) }, `{"session":1}`)
	}
	response := httptest.NewRecorder()
	flushes := 0
	w := stopOnFlush{response, func() {
		flushes++
		switch flushes {
		case 1:
			if pause := control("pause"); strings.TrimSpace(pause.Body.String()) != `{"paused":true}` {
				t.Fatalf("Pause failed: %s", pause.Body)
			}
			if resume := control("resume"); strings.TrimSpace(resume.Body.String()) != `{"paused":false}` {
				t.Fatalf("Resume failed: %s", resume.Body)
			}
		case 2:
			if pause := control("pause"); strings.TrimSpace(pause.Body.String()) != `{"paused":true}` {
				t.Fatalf("Second pause failed: %s", pause.Body)
			}
			if cancel := control("cancel"); cancel.Code != http.StatusNoContent {
				t.Fatal("Could not discard the paused solve")
			}
		}
	}}
	s.train(w, httptest.NewRequest(http.MethodPost, "/api/train", strings.NewReader(solveWithRunout)))
	if !strings.HasSuffix(strings.TrimSpace(response.Body.String()), `{"status":"cancelled"}`) {
		t.Fatalf("Discarded solve did not close its stream: %s", response.Body)
	}
	stream := call(t, s.train, solveWithRunout)
	if !strings.HasPrefix(stream.Body.String(), `{"session":2}`) || !strings.Contains(stream.Body.String(), `"iteration":1`) {
		t.Fatalf("Restart did not begin a new solve: %s", stream.Body)
	}
	call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, "node") }, `{"session":2,"path":[]}`)
	stale := httptest.NewRecorder()
	s.sessionRequest(stale, httptest.NewRequest(http.MethodPost, "/api/cancel", strings.NewReader(`{"session":1}`)), "cancel")
	if stale.Code != http.StatusNotFound {
		t.Fatalf("Stale session could control the restarted solve: HTTP %d", stale.Code)
	}
}

func TestExploitabilityCheckInterval(t *testing.T) {
	t.Setenv("TURBOFIRE_THREADS", "4")
	const setup = `"setup":{
		"ranges":{"hero":{"AA":1},"villain":{"KK":1}},
		"bets":{"hero":[2],"villain":[2]},"raise":null}}`
	for _, tc := range []struct {
		name   string
		params string
		checks []int
		status string
	}{
		{"default", `"iterations":8,`, []int{1, 3, 6, 8}, "limit"},
		{"custom", `"iterations":10,"exploitabilityCheckInterval":4,`, []int{1, 4, 8, 10}, "limit"},
		{"target reached", `"iterations":8,"target":1000,"exploitabilityCheckInterval":3,`, []int{1}, "target"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := testServer(t)
			stream := call(t, s.train, `{"board":"2s7sJs",`+tc.params+setup)
			var checks []int
			var completed int
			var final string
			for _, line := range strings.Split(strings.TrimSpace(stream.Body.String()), "\n") {
				var update struct {
					Iteration      int
					Status         string
					Exploitability *float64
				}
				if err := json.Unmarshal([]byte(line), &update); err != nil {
					t.Fatal(err)
				}
				if update.Iteration == 0 {
					continue
				}
				if update.Exploitability == nil {
					completed++
					if update.Iteration != completed || update.Status != "training" {
						t.Fatalf("Expected iteration update %d, got %s", completed, line)
					}
					continue
				}
				if update.Iteration != completed {
					t.Fatalf("Expected iteration %d before its exploitability, got %s", completed, line)
				}
				checks = append(checks, update.Iteration)
				final = update.Status
			}
			if !reflect.DeepEqual(checks, tc.checks) || completed != tc.checks[len(tc.checks)-1] || final != tc.status {
				t.Fatalf("Expected checks at %v and status %q, got: %s", tc.checks, tc.status, stream.Body.String())
			}
			call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, "node") }, `{"session":1,"path":[]}`)
		})
	}
}

func TestSolvedTreeKeepsRareActionsAndRunouts(t *testing.T) {
	t.Setenv("TURBOFIRE_THREADS", "4")
	s := testServer(t)
	input := `{"board":"6cJd7s","target":0,"iterations":4,"setup":{
		"ranges":{"hero":{"AA":1},"villain":{"KK":1}},
		"bets":{"hero":[2],"villain":[2]},"raise":null}}`
	stream := call(t, s.train, input)
	if !strings.Contains(stream.Body.String(), `"iteration":4`) || !strings.Contains(stream.Body.String(), `"status":"limit"`) {
		t.Fatalf("Expected four training iterations: %s", stream.Body.String())
	}
	type node struct {
		Kind    string
		Cards   []int
		Ranges  [][][]float64
		Actions []struct {
			Choice    int
			Label     string
			Frequency float64
		}
	}
	view := func(path string) node {
		t.Helper()
		res := call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, "node") },
			`{"session":1,"path":[`+path+`]}`)
		var result node
		if err := json.Unmarshal(res.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	afterBet := view("1")
	if len(afterBet.Actions) != 2 || afterBet.Actions[0].Label != "Call" || afterBet.Actions[0].Choice != 0 ||
		afterBet.Actions[0].Frequency <= 0 || afterBet.Actions[0].Frequency >= .02 ||
		afterBet.Actions[1].Label != "Fold" || afterBet.Actions[1].Choice != 1 ||
		math.Abs(afterBet.Actions[0].Frequency+afterBet.Actions[1].Frequency-1) > 1e-7 {
		t.Fatalf("Expected the original frequencies and choices for a rare call and a fold: %+v", afterBet.Actions)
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

func TestPotSettings(t *testing.T) {
	t.Setenv("TURBOFIRE_THREADS", "2")
	s := testServer(t)
	input := strings.Replace(solveWithRunout, `"setup":{`, `"exploitabilityCheckInterval":1,"setup":{"potSettings":{"startingPot":60,"heroStack":25,"villainStack":90},`, 1)
	call(t, s.train, input)
	res := call(t, func(w http.ResponseWriter, r *http.Request) { s.sessionRequest(w, r, "node") }, `{"session":1,"path":[]}`)
	var root struct {
		Pot     int
		Stacks  [2]int
		Actions []struct{ Chips int }
	}
	if err := json.Unmarshal(res.Body.Bytes(), &root); err != nil {
		t.Fatal(err)
	}
	if root.Pot != 60 || root.Stacks != [2]int{25, 90} || len(root.Actions) != 2 || root.Actions[1].Chips != 25 {
		t.Fatalf("Unexpected pot, stacks or capped bet: %+v", root)
	}
}
