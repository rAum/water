# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

class_name WaterFallHits
extends RefCounted
## What a body standing in a waterfall does to it. The water that hits the
## body is not lost: most of it runs off the body's sides and falls on
## there, so the sheet opens a gap under the body with a thicker, white rope
## of water down each side of it. The gap and the ropes travel down with the
## water and the fall is whole again from the top when the body leaves.
##
## The record is a small grid in the falling water's own frame: across the
## ribbon (u, 0..1) by time of flight since the lip. In that frame every
## parcel of water moves down at the same speed (one second per second), so
## "advecting" the grid down the fall is only a matter of moving a ring
## buffer's head one row per step. Each row is a slice of water that left
## the lip together, and carries per column:
##   - flux: how much water falls there, 1 = the undisturbed fall;
##   - momentum across the ribbon (flux x columns per second);
##   - aeration: 1 where the water was torn by a body.
## A blocker takes the flux out of the columns it covers and hands it, less
## what bursts off as spray, to the columns beside it with a push outward.
## Each step a disturbed row carries its flux sideways with its own velocity
## (conserving it), and the air slows that drift.
##
## The shader reads the grid at (u, head + time_of_flight / ROW_DT):
## r = flux / 2, g = aeration, b = sideways velocity (0.5 = none).

## Columns across the ribbon.
const COLS := 64
## Rows of flight time. ROWS * ROW_DT is the longest flight recorded
## (1.6 s: a 12.5 m fall); below that the sheet is left alone.
const ROWS := 64
const ROW_DT := 0.025
## Share of the caught water that bursts off the body as spray and does not
## rejoin the sheet (the splash particles stand for it).
const SPRAY_LOSS := 0.3
## The air slows water drifting sideways (per second).
const SIDE_DRAG := 3.0
## Turbulent mixing between neighbouring columns (per step, 0..0.25): the
## water beside a gap spreads into it, so the gap narrows as it falls.
const MIX := 0.1
## Fastest sideways drift: under one column per step.
const MAX_W := 0.9 / ROW_DT
const _CH := 3

var image: Image
var texture: ImageTexture
## Ring-buffer row that holds the water now at the lip (fractional: the
## shader interpolates between steps so the gap glides instead of ticking).
var head := 0.0
var active := false

var _q: PackedFloat32Array       # flux, 1 = undisturbed
var _m: PackedFloat32Array       # flux x sideways velocity (columns / s)
var _a: PackedFloat32Array       # aeration
var _taken: PackedByteArray      # this cell's water has met a body already
var _row_on: PackedByteArray
var _lo: PackedInt32Array        # disturbed column range per row
var _hi: PackedInt32Array
var _tq: PackedFloat32Array
var _tm: PackedFloat32Array
var _ta: PackedFloat32Array
var _data: PackedByteArray
var _head_row := 0
var _accum := 0.0
var _rows_on := 0
var _dirty := false


func _init() -> void:
	var n := COLS * ROWS
	_q.resize(n)
	_q.fill(1.0)
	_m.resize(n)
	_a.resize(n)
	_taken.resize(n)
	_row_on.resize(ROWS)
	_lo.resize(ROWS)
	_hi.resize(ROWS)
	_tq.resize(COLS)
	_tm.resize(COLS)
	_ta.resize(COLS)
	_data.resize(n * _CH)
	for i in n:
		_data[i * _CH] = 128
		_data[i * _CH + 2] = 128
	image = Image.create_from_data(COLS, ROWS, false, Image.FORMAT_RGB8, _data)
	texture = ImageTexture.create_from_image(image)


## Advances the water by delta seconds. Call once per frame, then mark().
## Water older than max_t seconds has landed and leaves the record.
func step(delta: float, max_t := ROW_DT * float(ROWS)) -> void:
	_accum += delta
	# (a long hitch is not replayed row by row: past ROWS steps the grid is
	# empty anyway)
	var n := mini(int(_accum / ROW_DT), ROWS + 1)
	_accum -= float(n) * ROW_DT
	if _accum > ROW_DT:
		_accum = 0.0
	var max_age := mini(int(ceil(max_t / ROW_DT)) + 2, ROWS)
	for k in n:
		_head_row = (_head_row - 1 + ROWS) % ROWS
		# the oldest water leaves the record; this row is the lip's now
		_reset_row(_head_row)
		if _rows_on == 0:
			continue
		for age in range(1, ROWS):
			var r := (_head_row + age) % ROWS
			if _row_on[r] == 0:
				continue
			if age > max_age:
				_reset_row(r)
			else:
				_drift_row(r)
	head = float(_head_row) - _accum / ROW_DT
	active = _rows_on > 0


## A body blocks the water at flight time t over the ribbon columns
## u0..u1 (0..1), with strength 0..1. The water it catches leaves its sides
## at out_speed (ribbon widths per second). The body is round: its sides
## meet the water round_t seconds later than its top does, so the gap
## starts as an arch, not as a straight edge.
func mark(t: float, u0: float, u1: float, strength: float, out_speed := 0.1, round_t := 0.0) -> void:
	var t_max := ROW_DT * float(ROWS - 2)
	if t < 0.0 or t > t_max:
		return
	var age := int(t / ROW_DT)
	var s := clampf(strength, 0.0, 1.0)
	var c0 := clampi(int(floor(u0 * float(COLS))), 0, COLS - 1)
	var c1 := clampi(int(ceil(u1 * float(COLS))), 0, COLS - 1)
	var mid := (float(c0) + float(c1)) * 0.5
	var half := maxf(float(c1 - c0) * 0.5, 0.5)
	var left := maxi(c0 - 1, 0)
	var right := mini(c1 + 1, COLS - 1)
	var w := minf(out_speed * float(COLS), MAX_W)
	var max_age := int(t_max / ROW_DT)
	for i in range(c0, c1 + 1):
		# (how far down the body's round top this column meets it)
		var x := clampf((float(i) - mid) / half, -1.0, 1.0)
		var a := age + int(round_t * (1.0 - sqrt(1.0 - x * x)) / ROW_DT + 0.5)
		if a > max_age:
			continue
		var r := (_head_row + a) % ROWS
		var o := r * COLS
		if _taken[o + i] != 0:
			continue
		_taken[o + i] = 1
		# soft shoulders: a body's edge only thins the water
		var e := s * clampf((1.0 - absf(x)) * 2.0 + 0.25, 0.0, 1.0)
		var take := _q[o + i] * e
		_q[o + i] -= take
		_m[o + i] *= 1.0 - e
		_a[o + i] = maxf(_a[o + i], e)
		# it runs off the nearer side
		var to := left if float(i) < mid or (float(i) == mid and (i & 1) == 0) else right
		var passed := take * (1.0 - SPRAY_LOSS)
		_q[o + to] += passed
		_m[o + to] += passed * (-w if to == left else w)
		_a[o + to] = 1.0
		if _row_on[r] == 0:
			_row_on[r] = 1
			_rows_on += 1
			_lo[r] = left
			_hi[r] = right
		else:
			_lo[r] = mini(_lo[r], left)
			_hi[r] = maxi(_hi[r], right)
		_write_row(r, _lo[r], _hi[r])
		active = true


## Flux (1 = undisturbed) of the water at flight time t in column col.
func flux_at(t: float, col: int) -> float:
	var r := (_head_row + int(t / ROW_DT)) % ROWS
	return _q[r * COLS + clampi(col, 0, COLS - 1)]


## Mean flux across the ribbon of the water at flight time t.
func mean_flux(t: float) -> float:
	var o := ((_head_row + int(t / ROW_DT)) % ROWS) * COLS
	var sum := 0.0
	for i in COLS:
		sum += _q[o + i]
	return sum / float(COLS)


## Uploads the grid if anything changed this frame.
func upload() -> void:
	if not _dirty:
		return
	_dirty = false
	# a new image each time: a render thread of its own may still be reading the last one
	image = Image.create_from_data(COLS, ROWS, false, Image.FORMAT_RGB8, _data)
	texture.update(image)


func _reset_row(r: int) -> void:
	if _row_on[r] == 0:
		return
	_row_on[r] = 0
	_rows_on -= 1
	var o := r * COLS
	for i in range(_lo[r], _hi[r] + 1):
		_q[o + i] = 1.0
		_m[o + i] = 0.0
		_a[o + i] = 0.0
	for i in COLS:
		_taken[o + i] = 0
	_write_row(r, _lo[r], _hi[r])


# One step of a disturbed row: every column's water moves sideways with its
# own velocity and is shared out over the two columns it lands between, so
# the row's flux and momentum are conserved.
func _drift_row(r: int) -> void:
	var o := r * COLS
	var lo := maxi(_lo[r] - 1, 0)
	var hi := mini(_hi[r] + 1, COLS - 1)
	for i in range(lo, hi + 1):
		_tq[i] = 0.0
		_tm[i] = 0.0
		_ta[i] = 0.0
	var drag := exp(-SIDE_DRAG * ROW_DT)
	for i in range(lo, hi + 1):
		var q := _q[o + i]
		if q < 1e-4:
			continue
		var m := _m[o + i]
		var x := clampf(float(i) + clampf(m / q, -MAX_W, MAX_W) * ROW_DT, float(lo), float(hi))
		var j := mini(int(x), hi - 1) if hi > lo else lo
		var f := x - float(j)
		var qa := q * _a[o + i]
		m *= drag
		_tq[j] += q * (1.0 - f)
		_tm[j] += m * (1.0 - f)
		_ta[j] += qa * (1.0 - f)
		if f > 0.0:
			_tq[j + 1] += q * f
			_tm[j + 1] += m * f
			_ta[j + 1] += qa * f
	# (aeration rides with the water: what was summed is flux x aeration.
	# An emptied column keeps its mark, it is the gap.)
	for i in range(lo, hi + 1):
		_ta[i] = clampf(_ta[i] / _tq[i], 0.0, 1.0) if _tq[i] > 1e-4 else _a[o + i]
	var nlo := COLS
	var nhi := -1
	for i in range(lo, hi + 1):
		var q := _tq[i]
		var m := _tm[i]
		# neighbours mix a little (the ends of the range keep their sum)
		if i > lo and i < hi:
			q += MIX * (_tq[i - 1] + _tq[i + 1] - 2.0 * _tq[i])
			m += MIX * (_tm[i - 1] + _tm[i + 1] - 2.0 * _tm[i])
		elif i > lo:
			q += MIX * (_tq[i - 1] - _tq[i])
			m += MIX * (_tm[i - 1] - _tm[i])
		elif i < hi:
			q += MIX * (_tq[i + 1] - _tq[i])
			m += MIX * (_tm[i + 1] - _tm[i])
		_q[o + i] = q
		_m[o + i] = m
		_a[o + i] = _ta[i]
		if absf(q - 1.0) > 0.02 or absf(m) > 0.05 or _ta[i] > 0.02:
			nlo = mini(nlo, i)
			nhi = i
	if nhi < 0:
		_lo[r] = lo
		_hi[r] = hi
		_reset_row(r)
		return
	# (settled water at the ends of the range leaves it)
	for i in range(lo, nlo):
		_q[o + i] = 1.0
		_m[o + i] = 0.0
		_a[o + i] = 0.0
	for i in range(nhi + 1, hi + 1):
		_q[o + i] = 1.0
		_m[o + i] = 0.0
		_a[o + i] = 0.0
	_lo[r] = nlo
	_hi[r] = nhi
	_write_row(r, lo, hi)


func _write_row(r: int, lo: int, hi: int) -> void:
	var o := r * COLS
	for i in range(lo, hi + 1):
		var b := (o + i) * _CH
		var q := _q[o + i]
		_data[b] = clampi(int(q * 128.0), 0, 255)
		_data[b + 1] = clampi(int(_a[o + i] * 255.0), 0, 255)
		var w := _m[o + i] / q if q > 1e-4 else 0.0
		_data[b + 2] = clampi(int(128.0 + w / MAX_W * 127.0), 0, 255)
	_dirty = true
