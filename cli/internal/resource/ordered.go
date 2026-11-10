package resource

import (
	"bytes"
	"encoding/json"
	"fmt"
)

// DecodeOrdered lê um objeto JSON preservando a ordem das chaves (valores como json.RawMessage), para regravar o
// arquivo sem embaralhar o diff do PR.
func DecodeOrdered(raw []byte) (OrderedMap, error) {
	dec := json.NewDecoder(bytes.NewReader(raw))
	tok, err := dec.Token()
	if err != nil {
		return nil, err
	}
	if d, ok := tok.(json.Delim); !ok || d != '{' {
		return nil, fmt.Errorf("esperava um objeto JSON")
	}
	var out OrderedMap
	for dec.More() {
		tok, err := dec.Token()
		if err != nil {
			return nil, err
		}
		var v json.RawMessage
		if err := dec.Decode(&v); err != nil {
			return nil, err
		}
		out = append(out, KV{tok.(string), v})
	}
	return out, nil
}

// Get devolve o valor da chave.
func (m OrderedMap) Get(key string) (any, bool) {
	for _, kv := range m {
		if kv.Key == key {
			return kv.Value, true
		}
	}
	return nil, false
}

// Delete remove a chave.
func (m OrderedMap) Delete(key string) OrderedMap {
	out := m[:0:0]
	for _, kv := range m {
		if kv.Key != key {
			out = append(out, kv)
		}
	}
	return out
}

// SetInOrder troca o valor da chave ou, se ela não existir, insere respeitando a ordem de referência (a do schema).
func (m OrderedMap) SetInOrder(key string, value any, order []string) OrderedMap {
	for i, kv := range m {
		if kv.Key == key {
			m[i].Value = value
			return m
		}
	}
	pos := map[string]int{}
	for i, k := range order {
		pos[k] = i
	}
	target, known := pos[key]
	for i, kv := range m {
		if p, ok := pos[kv.Key]; known && ok && p > target {
			out := append(OrderedMap{}, m[:i]...)
			out = append(out, KV{key, value})
			return append(out, m[i:]...)
		}
	}
	return append(m, KV{key, value})
}
