//! Machine-checked proofs of the merge rules, run with `cargo kani`.
//! Each harness holds for every possible value of its inputs, not for samples of them.
//!
//! `field` is generic but only ever compares and clones its values, so what matters is how
//! base, a and b relate to each other; a type with 256 values covers all of those cases.

use crate::merge::*;
use std::cmp::Ordering::{self, *};

/// Counters per vector: up to four devices, each with an edit or a merge counter.
const N: usize = 4;
type V = [u64; N];

fn rel(a: &V, b: &V) -> Option<Ordering> {
    relation(a.iter().copied().zip(b.iter().copied()))
}
fn le(a: &V, b: &V) -> bool {
    (0..N).all(|i| a[i] <= b[i])
}
fn any_order() -> Ordering {
    match kani::any::<u8>() % 3 {
        0 => Less,
        1 => Equal,
        _ => Greater,
    }
}
fn flip(c: Choice) -> Choice {
    match c {
        Choice::Mine => Choice::Theirs,
        Choice::Theirs => Choice::Mine,
        Choice::Combine => Choice::Combine,
    }
}

/// The comparison is exactly the containment order on histories.
#[kani::proof]
#[kani::unwind(34)] // Comparing the arrays goes byte by byte.
fn relation_is_containment() {
    let (a, b): (V, V) = (kani::any(), kani::any());
    let want = match (le(&a, &b), le(&b, &a)) {
        (true, true) => Some(Equal),
        (true, false) => Some(Less),
        (false, true) => Some(Greater),
        _ => None,
    };
    assert!(rel(&a, &b) == want);
    assert!(rel(&b, &a) == want.map(Ordering::reverse));
    assert!((want == Some(Equal)) == (a == b));
}

#[kani::proof]
#[kani::unwind(6)]
fn relation_is_transitive() {
    let (a, b, c): (V, V, V) = (kani::any(), kani::any(), kani::any());
    kani::assume(rel(&a, &b) == Some(Less) && rel(&b, &c) == Some(Less));
    assert!(rel(&a, &c) == Some(Less));
}

/// After a merge the result strictly contains both concurrent inputs, so neither is ever
/// merged again, and it contains nothing that was in neither.
#[kani::proof]
#[kani::unwind(6)]
fn a_merge_supersedes_both_sides() {
    let (a, b, c): (V, V, V) = (kani::any(), kani::any(), kani::any());
    kani::assume(rel(&a, &b).is_none());
    let j: V = std::array::from_fn(|i| a[i].max(b[i]));
    assert!(rel(&a, &j) == Some(Less) && rel(&b, &j) == Some(Less));
    if le(&a, &c) && le(&b, &c) {
        assert!(le(&j, &c));
    }
}

/// Two devices looking at the same pair always choose the same version.
#[kani::proof]
fn choice_is_symmetric() {
    let e: Option<Ordering> = kani::any::<bool>().then(any_order);
    let r = any_order();
    let (x, y) = (choose(e, r), choose(e.map(Ordering::reverse), r.reverse()));
    if e == Some(Equal) && r == Equal {
        return; // Identical contents: either is right.
    }
    assert!(y == flip(x));
}

/// Texts are combined only when both sides have edits the other lacks, and a version is never
/// dropped in favour of one that misses some of its edits.
#[kani::proof]
#[kani::unwind(6)]
fn choice_never_drops_an_edit() {
    let (a, b): (V, V) = (kani::any(), kani::any());
    match choose(rel(&a, &b), any_order()) {
        Choice::Mine => assert!(le(&b, &a)),
        Choice::Theirs => assert!(le(&a, &b)),
        Choice::Combine => assert!(!le(&a, &b) && !le(&b, &a)),
    }
}

fn newer(a: i64, b: i64) -> Option<bool> {
    match a.cmp(&b) {
        Greater => Some(true),
        Less => Some(false),
        Equal => None,
    }
}

#[kani::proof]
fn field_merges_three_ways() {
    let (o, a, b): (Option<u8>, u8, u8) = (kani::any(), kani::any(), kani::any());
    let (ta, tb): (i64, i64) = (kani::any(), kani::any());
    let r = field(o.as_ref(), &a, &b, newer(ta, tb));
    assert!(r == field(o.as_ref(), &b, &a, newer(tb, ta)));
    assert!(r == a || r == b);
    if o == Some(a) {
        assert!(r == b);
    }
    if o == Some(b) {
        assert!(r == a);
    }
    if o != Some(a) && o != Some(b) && ta > tb {
        assert!(r == a);
    }
}

#[kani::proof]
fn an_edit_beats_the_trash() {
    let (o, a, b): (Option<Option<i64>>, Option<i64>, Option<i64>) = (kani::any(), kani::any(), kani::any());
    let (ea, eb): (bool, bool) = (kani::any(), kani::any());
    let (ta, tb): (i64, i64) = (kani::any(), kani::any());
    let r = trash(o.as_ref(), a, b, (ea, eb), newer(ta, tb));
    assert!(r == trash(o.as_ref(), b, a, (eb, ea), newer(tb, ta)));
    assert!(r == a || r == b);
    if (ea && a.is_none()) || (eb && b.is_none()) {
        assert!(r.is_none());
    }
}

#[kani::proof]
fn creation_time_is_the_earliest_known() {
    let (a, b, c): (i64, i64, i64) = (kani::any(), kani::any(), kani::any());
    let r = created(a, b);
    assert!(r == created(b, a) && created(a, a) == a);
    assert!(created(r, c) == created(a, created(b, c)));
    assert!((r == 0) == (a == 0 && b == 0));
    assert!((a == 0 || r <= a) && (b == 0 || r <= b));
}

#[kani::proof]
fn tags_merge_three_ways() {
    let (o, a, b): (bool, bool, bool) = (kani::any(), kani::any(), kani::any());
    let r = keep_tag(o, a, b);
    assert!(r == keep_tag(o, b, a));
    // Whoever changed the tag gets their way; both can only have changed it to the same thing.
    assert!(r == if a != o { a } else { b });
}
