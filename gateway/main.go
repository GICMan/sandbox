package main

import (
	"bytes"
	"encoding/json"
	"io"
	"log"
	"maps"
	"net/http"
	"os"
	"strings"
)

type Gateway struct {
	ApiKey string
}

type ToolCall struct {
	Type        string         `json:"type"`
	Name        string         `json:"name"`
	Description string         `json:"description"`
	Strict      bool           `json:"strict"`
	Parameters  map[string]any `json:"parameters"`
}

type Session struct {
	Input []map[string]any `json:"input"`
	Tools []ToolCall       `json:"tools"`
}

func (g *Gateway) handler(w http.ResponseWriter, r *http.Request) {
	defer r.Body.Close()

	var session Session
	decoder := json.NewDecoder(r.Body)

	if err := decoder.Decode(&session); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}

	tools := make([]ToolCall, 0)
	for _, tool := range session.Tools {
		if tool.Type == "function" {
			tools = append(tools, tool)
		}
	}

	body, _ := json.Marshal(map[string]any{
		"model":  "deepseek/deepseek-v4.1-flash-1017",
		"input":  session.Input,
		"tools":  tools,
		"stream": true,
	})

	req, _ := http.NewRequest("POST", "https://openrouter.ai/api/v1/responses", bytes.NewReader(body))

	req.Header.Set("Authorization", "Bearer "+g.ApiKey)
	req.Header.Set("Content-Type", "application/json")

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		panic(err)
	}
	defer resp.Body.Close()

	maps.Copy(w.Header(), resp.Header)
	w.WriteHeader(resp.StatusCode)

	rc := http.NewResponseController(w)
	buf := make([]byte, 32*1024)

	for {
		n, readErr := resp.Body.Read(buf)

		if n > 0 {
			if _, err := w.Write(buf[:n]); err != nil {
				log.Printf("write response: %v", err)
				return
			}
			if err := rc.Flush(); err != nil {
				log.Printf("flush response: %v", err)
				return
			}
		}

		if readErr != nil {
			if readErr != io.EOF {
				log.Printf("read upstream: %v", readErr)
			}
			return
		}
	}
}

func main() {
	apiKey, err := os.ReadFile("/run/secrets/api_key")
	if err != nil {
		log.Fatal(err)
	}

	gateway := Gateway{
		strings.TrimSpace(string(apiKey)),
	}
	http.HandleFunc("/", gateway.handler)
	log.Fatal(http.ListenAndServe("10.10.10.10:8080", nil))
}
