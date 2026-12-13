// PKGPATH: gno.land/r/demo/buggy_vault
package buggy_vault

// Buggy contract: missing `@requires bal >= amt`, so `result >= 0` cannot be proven!
// @requires bal >= 0
// @requires amt >= 0
// @ensures result >= 0
func UnsafeWithdraw(bal int, amt int) int {
	return bal - amt
}

func main() {
	println(UnsafeWithdraw(10, 50))
}
