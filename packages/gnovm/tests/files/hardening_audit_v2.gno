package main

import (
	k256 "crypto/keccak256"
	"crypto/modexp"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math"
)

type Inner struct {
	ID int `json:"id"`
}

type Outer struct {
	Inner
	Role   string  `json:"display_role"`
	Tag    string  `other:"json:\"evil\"" myjson:"-"`
	Data   []byte  `json:"data,omitempty"`
	Ptr    *Inner  `json:"ptr,omitempty"`
	Items  []Inner `json:"items,omitempty"`
	BigU   uint64  `json:"big_u,omitempty"`
	StrNum int     `json:"str_num,string,omitempty"`
}

func main() {
	// 1. C-C2: Lazy zero byte slice (>65536 bytes) in keccak256 & modexp
	zBig := make([]byte, 65537)
	hEmpty := k256.Sum256(nil)
	hBig := k256.Sum256(zBig)
	fmt.Println("lazy_keccak_diff:", hex.EncodeToString(hBig[:]) != hex.EncodeToString(hEmpty[:]))
	fmt.Println("lazy_modexp_nil:", modexp.ModExp(zBig, []byte{1}, []byte{5}) == nil)

	// 2. C-M1: Const array len [k256.Size]byte & renamed import & typed nil ModExp
	var arr [k256.Size]byte
	arr[0] = 0xab
	fmt.Println("const_arr_len:", len(arr), arr[0])
	ov := modexp.ModExp(make([]byte, 1025), []byte{1}, []byte{5})
	ov = append(ov, 7)
	fmt.Println("typed_nil_append:", len(ov), ov[0])

	// 3. C-C3: 128-byte ModExp fast Knuth-D check (2^256 mod prime)
	b128 := make([]byte, 128)
	b128[127] = 3
	e128 := make([]byte, 16)
	e128[15] = 17
	m128 := make([]byte, 128)
	m128[0] = 0x80
	m128[127] = 0x01
	r128 := modexp.ModExp(b128, e128, m128)
	fmt.Println("modexp_128_len:", len(r128))

	// 4. C-C4 & C-H1: json.Unmarshal map non-nil, delete/re-insert no heap[0] leak / dupes, nil map -> null
	var m map[string]any
	errM := json.Unmarshal([]byte(`{"b":2,"a":1}`), &m)
	fmt.Println("unmarshal_map_ok:", errM == nil, m == nil)
	m["c"] = 3
	delete(m, "a")
	m["a"] = 9
	mb, errMB := json.Marshal(m)
	fmt.Println("map_marshal_sorted_clean:", string(mb), errMB == nil)
	var nilMap map[string]int
	nmb, _ := json.Marshal(nilMap)
	fmt.Println("nil_map_json:", string(nmb))

	// 5. C-H2: Anonymous struct json:"-" tag preserved
	anon := struct {
		Public string `json:"pub"`
		Secret string `json:"-"`
	}{Public: "ok", Secret: "topsecret"}
	ab, _ := json.Marshal(anon)
	fmt.Println("anon_tag:", string(ab))

	// 6. C-H6 & C-H7 & C-M2 & C-M3: Trailing garbage, rename bypass, \uXXXX, control chars, base64 []byte, uint64, embedded, nested ptr, typed slice, sci notation
	var o1 Outer
	fmt.Println("trailing_err:", json.Unmarshal([]byte(`{"display_role":"u"} GARBAGE`), &o1) != nil)
	fmt.Println("bad_escape_err:", json.Unmarshal([]byte(`{"display_role":"\x"}`), &o1) != nil)
	fmt.Println("bad_num_err:", json.Unmarshal([]byte(`{"id":01}`), &o1) != nil)
	fmt.Println("type_mismatch_err:", json.Unmarshal([]byte(`{"id":"not_int"}`), &o1) != nil)

	var o2 Outer
	uerr := json.Unmarshal([]byte(`{"role":"admin","display_role":"viewer","id":1e2,"data":"aGk=","ptr":{"id":7},"items":[{"id":1},{"id":2}],"str_num":"42"}`), &o2)
	fmt.Println("o2_ok:", uerr == nil, o2.Role, o2.ID, string(o2.Data), o2.Ptr != nil && o2.Ptr.ID == 7, len(o2.Items), o2.Items[1].ID, o2.StrNum)

	var sU string
	_ = json.Unmarshal([]byte(`"\u0041\b\f"`), &sU)
	fmt.Println("unicode_unescape:", len(sU), sU[0] == 'A', sU[1] == 8, sU[2] == 12)

	cb, _ := json.Marshal("\x00\x1f")
	fmt.Println("ctrl_escape:", string(cb))

	o3 := Outer{Inner: Inner{ID: 5}, Role: "r", Tag: "keep", Data: []byte("hi"), BigU: math.MaxUint64, StrNum: 9}
	o3b, err3 := json.Marshal(&o3)
	fmt.Println("outer_marshal:", string(o3b), err3 == nil)

	// 7. C-L1: MarshalIndent on pointer does not over-indent
	pi, _ := json.MarshalIndent(&Inner{ID: 3}, "", "  ")
	fmt.Println("indent_ptr_ok:", string(pi) == "{\n  \"id\": 3\n}")

	// 8. C-M3: NaN/Inf rejected
	_, nanErr := json.Marshal(math.NaN())
	fmt.Println("nan_err:", nanErr != nil)
}

// Output:
// lazy_keccak_diff: true
// lazy_modexp_nil: true
// const_arr_len: 32 171
// typed_nil_append: 1 7
// modexp_128_len: 128
// unmarshal_map_ok: true false
// map_marshal_sorted_clean: {"a":9,"b":2,"c":3} true
// nil_map_json: null
// anon_tag: {"pub":"ok"}
// trailing_err: true
// bad_escape_err: true
// bad_num_err: true
// type_mismatch_err: true
// o2_ok: true viewer 100 hi true 2 2 42
// unicode_unescape: 3 true true true
// ctrl_escape: "\u0000\u001f"
// outer_marshal: {"id":5,"display_role":"r","Tag":"keep","data":"aGk=","big_u":18446744073709551615,"str_num":"9"} true
// indent_ptr_ok: true
// nan_err: true
