package main

import (
	"crypto/keccak256"
	"crypto/modexp"
	"encoding/hex"
	"encoding/json"
	"fmt"
)

type Profile struct {
	UserName string `json:"user_name"`
	Age      int    `json:"age,omitempty"`
	Bio      string `json:"bio,omitempty"`
	Secret   string `json:"-"`
	internal int
}

func main() {
	// 1. crypto/keccak256 known Ethereum / upstream gno.land vectors
	dEmpty := keccak256.Sum256(nil)
	dAbc := keccak256.Sum256([]byte("abc"))
	dHello := keccak256.Sum256([]byte("hello"))
	fmt.Println("keccak_size:", keccak256.Size)
	fmt.Println("keccak_empty:", hex.EncodeToString(dEmpty[:]))
	fmt.Println("keccak_abc:", hex.EncodeToString(dAbc[:]))
	fmt.Println("keccak_hello:", hex.EncodeToString(dHello[:]))

	// 2. crypto/modexp EIP-198 / EIP-7823 vectors
	r1 := modexp.ModExp([]byte{3}, []byte{5}, []byte{13})
	base2 := []byte{2}
	exp256 := []byte{1, 0} // 256
	mod32 := make([]byte, 32)
	for i := 0; i < 31; i++ {
		mod32[i] = 0xff
	}
	mod32[31] = 0x43 // 2^256 - 189
	r2 := modexp.ModExp(base2, exp256, mod32)
	r3 := modexp.ModExp([]byte{7}, []byte{0}, []byte{1})
	r4 := modexp.ModExp([]byte{7}, []byte{3}, []byte{0, 0})
	big := make([]byte, 1025)
	r5 := modexp.ModExp(big, []byte{1}, []byte{5})
	fmt.Println("modexp_max:", modexp.MaxOperandLen)
	fmt.Println("modexp_3_5_13:", hex.EncodeToString(r1))
	fmt.Println("modexp_2_256:", hex.EncodeToString(r2))
	fmt.Println("modexp_mod1:", hex.EncodeToString(r3))
	fmt.Println("modexp_mod0:", hex.EncodeToString(r4))
	fmt.Println("modexp_oversized_nil:", r5 == nil)

	// 3. encoding/json struct tag reflection (custom name, omitempty, "-", unexported, Unmarshal, MarshalIndent)
	p := Profile{UserName: "alice", Age: 0, Bio: "builder", Secret: "topsecret", internal: 99}
	b, err := json.Marshal(p)
	fmt.Println("json_marshal:", string(b), "err:", err)
	bi, err2 := json.MarshalIndent(p, "", "  ")
	fmt.Println("json_indent_ok:", err2 == nil && len(bi) > len(b))

	var p2 Profile
	uerr := json.Unmarshal([]byte(`{"user_name":"bob","age":42,"Secret":"ignored"}`), &p2)
	fmt.Println("json_unmarshal:", p2.UserName, p2.Age, p2.Bio, p2.Secret == "", "err:", uerr)
}

// Output:
// keccak_size: 32
// keccak_empty: c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470
// keccak_abc: 4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45
// keccak_hello: 1c8aff950685c2ed4bc3174f3472287b56d9517b9c948127319a09a7a36deac8
// modexp_max: 1024
// modexp_3_5_13: 09
// modexp_2_256: 00000000000000000000000000000000000000000000000000000000000000bd
// modexp_mod1: 00
// modexp_mod0: 0000
// modexp_oversized_nil: true
// json_marshal: {"user_name":"alice","bio":"builder"} err: <nil>
// json_indent_ok: true
// json_unmarshal: bob 42  true err: <nil>
