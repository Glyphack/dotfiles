// fzy fuzzy matching.
// Source: https://github.com/swarn/fzy-lua (src/fzy_lua.lua)
//
// The MIT License (MIT)
//
// Copyright (c) 2020 Seth Warn
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

const SCORE_GAP_LEADING = -0.005;
const SCORE_GAP_TRAILING = -0.005;
const SCORE_GAP_INNER = -0.01;
const SCORE_MATCH_CONSECUTIVE = 1.0;
const SCORE_MATCH_SLASH = 0.9;
const SCORE_MATCH_WORD = 0.8;
const SCORE_MATCH_CAPITAL = 0.7;
const SCORE_MATCH_DOT = 0.6;
const SCORE_MAX = Infinity;
const SCORE_MIN = -Infinity;
const MATCH_MAX_LENGTH = 1024;

// Positions and lengths count UTF-16 units, and the first position is 0.

// True when needle is a subsequence of haystack. Usually called before score or positions.
function has_match(needle: string, haystack: string, case_sensitive = false): boolean {
	if (!case_sensitive) {
		needle = needle.toLowerCase();
		haystack = haystack.toLowerCase();
	}

	let j = 0;
	for (let i = 0; i < needle.length; i++) {
		j = haystack.indexOf(needle[i], j);
		if (j === -1) {
			return false;
		}
		j = j + 1;
	}

	return true;
}

function is_lower(c: string): boolean {
	return c >= "a" && c <= "z";
}

function is_upper(c: string): boolean {
	return c >= "A" && c <= "Z";
}

function precompute_bonus(haystack: string): number[] {
	const match_bonus: number[] = [];

	let last_char = "/";
	for (let i = 0; i < haystack.length; i++) {
		const this_char = haystack[i];
		if (last_char === "/" || last_char === "\\") {
			match_bonus[i] = SCORE_MATCH_SLASH;
		} else if (last_char === "-" || last_char === "_" || last_char === " ") {
			match_bonus[i] = SCORE_MATCH_WORD;
		} else if (last_char === ".") {
			match_bonus[i] = SCORE_MATCH_DOT;
		} else if (is_lower(last_char) && is_upper(this_char)) {
			match_bonus[i] = SCORE_MATCH_CAPITAL;
		} else {
			match_bonus[i] = 0;
		}

		last_char = this_char;
	}

	return match_bonus;
}

function compute(needle: string, haystack: string, D: number[][], M: number[][], case_sensitive: boolean): void {
	// The match bonuses must be computed before the arguments are converted to
	// lowercase, since there are bonuses for camelCase.
	const match_bonus = precompute_bonus(haystack);
	const n = needle.length;
	const m = haystack.length;

	if (!case_sensitive) {
		needle = needle.toLowerCase();
		haystack = haystack.toLowerCase();
	}

	for (let i = 0; i < n; i++) {
		D[i] = [];
		M[i] = [];

		let prev_score = SCORE_MIN;
		const gap_score = i === n - 1 ? SCORE_GAP_TRAILING : SCORE_GAP_INNER;
		const needle_char = needle[i];

		for (let j = 0; j < m; j++) {
			if (needle_char === haystack[j]) {
				let score = SCORE_MIN;
				if (i === 0) {
					score = j * SCORE_GAP_LEADING + match_bonus[j];
				} else if (j > 0) {
					const a = M[i - 1][j - 1] + match_bonus[j];
					const b = D[i - 1][j - 1] + SCORE_MATCH_CONSECUTIVE;
					score = Math.max(a, b);
				}
				D[i][j] = score;
				prev_score = Math.max(score, prev_score + gap_score);
				M[i][j] = prev_score;
			} else {
				D[i][j] = SCORE_MIN;
				prev_score = prev_score + gap_score;
				M[i][j] = prev_score;
			}
		}
	}
}

const SLASH_CODE = 47;
const CAPITAL_A_CODE = 65;
const CAPITAL_Z_CODE = 90;
const ASCII_SIZE = 128;

// Bonus of a character by the code of the character before it. Only ASCII
// characters give a bonus to the next one.
const BONUS_OF_CAPITAL = new Float64Array(ASCII_SIZE);
const BONUS_OF_OTHER = new Float64Array(ASCII_SIZE);
for (let code = 0; code < ASCII_SIZE; code++) {
	const before = String.fromCharCode(code);
	BONUS_OF_CAPITAL[code] = precompute_bonus(`${before}A`)[1];
	BONUS_OF_OTHER[code] = precompute_bonus(`${before}a`)[1];
}

// Working memory of score. Each row of D and M needs only the row before it.
const bonus = new Float64Array(MATCH_MAX_LENGTH);
const haystack_codes = new Uint16Array(MATCH_MAX_LENGTH);
const D_rows = [new Float64Array(MATCH_MAX_LENGTH), new Float64Array(MATCH_MAX_LENGTH)];
const M_rows = [new Float64Array(MATCH_MAX_LENGTH), new Float64Array(MATCH_MAX_LENGTH)];

// Returns a matching score, higher for better matches. needle must be a
// subsequence of haystack, or the result is undefined.
function score(needle: string, haystack: string, case_sensitive = false): number {
	const n = needle.length;
	const m = haystack.length;

	if (n === 0 || m === 0 || m > MATCH_MAX_LENGTH || n > m) {
		return SCORE_MIN;
	}
	if (n === m) {
		return SCORE_MAX;
	}

	// The bonuses come from the text as it is, since there are bonuses for camelCase.
	let last_code = SLASH_CODE;
	for (let j = 0; j < m; j++) {
		const code = haystack.charCodeAt(j);
		if (last_code >= ASCII_SIZE) {
			bonus[j] = 0;
		} else if (code >= CAPITAL_A_CODE && code <= CAPITAL_Z_CODE) {
			bonus[j] = BONUS_OF_CAPITAL[last_code];
		} else {
			bonus[j] = BONUS_OF_OTHER[last_code];
		}
		last_code = code;
	}

	// Lower case text is never shorter. When it is longer, only its first n or m
	// units count.
	if (!case_sensitive) {
		needle = needle.toLowerCase();
		haystack = haystack.toLowerCase();
	}
	for (let j = 0; j < m; j++) {
		haystack_codes[j] = haystack.charCodeAt(j);
	}

	let [D_before, D] = D_rows;
	let [M_before, M] = M_rows;
	for (let i = 0; i < n; i++) {
		let prev_score = SCORE_MIN;
		const gap_score = i === n - 1 ? SCORE_GAP_TRAILING : SCORE_GAP_INNER;
		const needle_code = needle.charCodeAt(i);

		for (let j = 0; j < m; j++) {
			prev_score = prev_score + gap_score;
			let score = SCORE_MIN;
			if (needle_code === haystack_codes[j]) {
				if (i === 0) {
					score = j * SCORE_GAP_LEADING + bonus[j];
				} else if (j > 0) {
					const a = M_before[j - 1] + bonus[j];
					const b = D_before[j - 1] + SCORE_MATCH_CONSECUTIVE;
					score = a > b ? a : b;
				}
				if (score > prev_score) {
					prev_score = score;
				}
			}
			D[j] = score;
			M[j] = prev_score;
		}
		[D_before, D] = [D, D_before];
		[M_before, M] = [M, M_before];
	}
	return M_before[m - 1];
}

// Returns where each character of needle is matched in haystack in the optimal
// match, and the same score that score returns. needle must be a subsequence
// of haystack, or the result is undefined.
function positions(needle: string, haystack: string, case_sensitive = false): [number[], number] {
	const n = needle.length;
	const m = haystack.length;

	if (n === 0 || m === 0 || m > MATCH_MAX_LENGTH || n > m) {
		return [[], SCORE_MIN];
	}
	if (n === m) {
		const consecutive: number[] = [];
		for (let i = 0; i < n; i++) {
			consecutive[i] = i;
		}
		return [consecutive, SCORE_MAX];
	}

	const D: number[][] = [];
	const M: number[][] = [];
	compute(needle, haystack, D, M, case_sensitive);

	const found = new Array<number>(n);
	let match_required = false;
	let j = m - 1;
	for (let i = n - 1; i >= 0; i--) {
		while (j >= 0) {
			if (D[i][j] !== SCORE_MIN && (match_required || D[i][j] === M[i][j])) {
				match_required = i !== 0 && j !== 0 && M[i][j] === D[i - 1][j - 1] + SCORE_MATCH_CONSECUTIVE;
				found[i] = j;
				j = j - 1;
				break;
			}
			j = j - 1;
		}
	}

	return [found, M[n - 1][m - 1]];
}

// Applies has_match and positions to an array of haystacks. Returns one
// [index, positions, score] entry per matching line, index being the place of
// the line in haystacks.
function filter(needle: string, haystacks: string[], case_sensitive = false): [number, number[], number][] {
	const result: [number, number[], number][] = [];

	haystacks.forEach((line, i) => {
		if (has_match(needle, line, case_sensitive)) {
			const [p, s] = positions(needle, line, case_sensitive);
			result.push([i, p, s]);
		}
	});

	return result;
}

// The lowest value returned by score. It is returned for an empty needle, and
// for a needle or haystack larger than get_max_length, so it can be used as a
// sentinel.
function get_score_min(): number {
	return SCORE_MIN;
}

// The score returned for exact matches. This is the highest possible score.
function get_score_max(): number {
	return SCORE_MAX;
}

// The maximum size for which fzy will evaluate scores.
function get_max_length(): number {
	return MATCH_MAX_LENGTH;
}

// Scores other than get_score_min are greater than this value.
function get_score_floor(): number {
	return MATCH_MAX_LENGTH * SCORE_GAP_INNER;
}

// Scores other than get_score_max are less than this value.
function get_score_ceiling(): number {
	return MATCH_MAX_LENGTH * SCORE_MATCH_CONSECUTIVE;
}

function get_implementation_name(): string {
	return "js";
}

export const fzy = {
	has_match,
	score,
	positions,
	filter,
	get_score_min,
	get_score_max,
	get_max_length,
	get_score_floor,
	get_score_ceiling,
	get_implementation_name,
};
