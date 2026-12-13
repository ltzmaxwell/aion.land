// PKGPATH: gno.land/r/demo/verified_vault
package verified_vault

// @requires bal >= 0
// @requires amt >= 0
// @requires bal >= amt
// @ensures result >= 0
// @ensures result == bal - amt
func SafeWithdraw(bal int, amt int) int {
	return bal - amt
}

// @requires x >= 0
// @requires lo >= 0
// @requires hi >= lo
// @ensures result >= lo
// @ensures result <= hi
func Clamp(x int, lo int, hi int) int {
	if x < lo {
		return lo
	}
	if x > hi {
		return hi
	}
	return x
}

func main() {
	println("withdraw:", SafeWithdraw(100, 30))
	println("clamp:", Clamp(250, 0, 100))
}

// Output:
// withdraw: 70
// clamp: 100
