# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends SceneTree
## The flux grid of a waterfall (WaterFallHits) on its own: a body takes the
## water out of its columns and hands it to its sides, the row then conserves
## what it carries, the gap rides down and the grid empties after the body
## leaves. Also times a step with a body in the fall.
## Run: godot --headless --path . --script tools/fall_flux_check.gd

var _errors := 0


func _fail(msg: String) -> void:
	_errors += 1
	print("FAIL: ", msg)


func _init() -> void:
	var h := WaterFallHits.new()
	var dt := WaterFallHits.ROW_DT
	var cols := WaterFallHits.COLS
	# a body 10 columns wide at 0.5 s of flight, for one second
	var t_body := 0.5
	var u0 := 27.0 / cols
	var u1 := 36.0 / cols
	var usec := 0
	for k in 40:
		var t0 := Time.get_ticks_usec()
		h.step(dt, 1.2)
		h.mark(t_body, u0, u1, 1.0, 0.1)
		usec += Time.get_ticks_usec() - t0
	print("step + mark with a body in the fall: %.0f us" % (usec / 40.0))
	if not h.active:
		_fail("a body left no record")
	# at the body: nothing under its middle, more than the fall beside it
	var mid := h.flux_at(t_body + dt, 31)
	var beside := maxf(h.flux_at(t_body + dt, 25), h.flux_at(t_body + dt, 26))
	var far := h.flux_at(t_body + dt, 5)
	var above := h.flux_at(t_body - 2.0 * dt, 31)
	print("flux under the body %.2f, beside it %.2f, far %.2f, above %.2f" % [mid, beside, far, above])
	if mid > 0.05:
		_fail("water falls on through the body (%.2f)" % mid)
	if beside < 1.5:
		_fail("the caught water did not run off the body's side (%.2f)" % beside)
	if absf(far - 1.0) > 1e-3 or absf(above - 1.0) > 1e-3:
		_fail("the fall is disturbed away from the body")
	# caught: 7 full columns + 2 shoulders of 0.25 + ... ; a row must carry
	# on what it had right below the body, all the way down
	var just := h.mean_flux(t_body + dt)
	var low := h.mean_flux(t_body + 0.6)
	print("mean flux just below %.4f, 0.6 s later %.4f" % [just, low])
	if absf(just - low) > 0.01:
		_fail("a row lost or gained water on the way down")
	if just > 0.999 or just < 0.9:
		_fail("spray loss out of range (%.3f)" % just)
	# the gap stays under the body and the ropes stay near it
	var low_mid := h.flux_at(t_body + 0.6, 31)
	var lo_edge := -1
	var hi_edge := -1
	for i in cols:
		if absf(h.flux_at(t_body + 0.6, i) - 1.0) > 0.05:
			if lo_edge < 0:
				lo_edge = i
			hi_edge = i
	print("0.6 s below: flux mid %.2f, disturbed columns %d..%d" % [low_mid, lo_edge, hi_edge])
	if low_mid > 0.5:
		_fail("the gap closed in the air (%.2f)" % low_mid)
	# ... but narrows: the water beside it spreads in
	var w_top := 0
	var w_low := 0
	for i in cols:
		if h.flux_at(t_body + dt, i) < 0.5:
			w_top += 1
		if h.flux_at(t_body + 0.6, i) < 0.5:
			w_low += 1
	print("gap width: %d columns below the body, %d columns 0.6 s later" % [w_top, w_low])
	if w_low >= w_top:
		_fail("the gap does not narrow as it falls")
	if lo_edge < 14 or hi_edge > 49:
		_fail("the deflected water spread over the whole fall")
	# a round body (20 columns wide): its sides meet the water later than
	# its middle, so the gap starts as an arch
	var h2 := WaterFallHits.new()
	for k in 30:
		h2.step(dt, 1.2)
		h2.mark(0.3, 22.0 / cols, 41.0 / cols, 1.0, 0.1, 0.2)
	var arch_mid := h2.flux_at(0.3 + dt, 31)
	var arch_side := h2.flux_at(0.3 + dt, 24)
	var arch_side_low := h2.flux_at(0.3 + 0.2, 24)
	print("round body: flux right below its top: middle %.2f, side %.2f; side lower down %.2f" % [arch_mid, arch_side, arch_side_low])
	if arch_mid > 0.05 or arch_side < 0.9 or arch_side_low > 0.5:
		_fail("the gap under a round body is not an arch")
	# the body leaves: the gap goes down with the water, then nothing is left
	for k in 8:
		h.step(dt, 1.2)
	if h.flux_at(t_body + dt, 31) < 0.99:
		_fail("a gap stays where the body was")
	if h.flux_at(t_body + 10.0 * dt, 31) > 0.3:
		_fail("the gap did not travel down")
	for k in 60:
		h.step(dt, 1.2)
	if h.active:
		_fail("the grid is not empty after the water has landed")
	for i in cols * WaterFallHits.ROWS:
		if h._q[i] != 1.0 or h._taken[i] != 0:
			_fail("cell %d not reset" % i)
			break
	print("fall_flux_check: %d error(s)" % _errors)
	quit(0 if _errors == 0 else 1)
