// The check-build process writes one export, on one thread. Each key owns
// a reference until exit so a compacted or freshly normalized node stays valid.
// Use Lean's BEq Expr on hash collisions, including alpha-equivalent binders.
#include <lean/lean.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

extern uint8_t lean_expr_eqv(b_lean_obj_arg, b_lean_obj_arg);

typedef struct {
    lean_object *expr;
    uint32_t hash;
    uint32_t id;
} entry;

// Grow individual partitions so a resize never duplicates the full index.
typedef struct {
    entry *slots;
    size_t capacity, used;
} partition;

static partition parts[256];
static uint32_t count;

static size_t bucket(uint32_t hash, size_t mask) {
    return ((hash ^ (hash >> 16)) * UINT32_C(0x9e3779b1)) & mask;
}

static void grow(partition *p) {
    size_t next = p->capacity ? 2 * p->capacity : 32;
    entry *table = calloc(next, sizeof(entry));
    if (!table) lean_internal_panic_out_of_memory();
    for (size_t i = 0; i < p->capacity; ++i) {
        if (!p->slots[i].expr) continue;
        size_t j = bucket(p->slots[i].hash, next - 1);
        while (table[j].expr) j = (j + 1) & (next - 1);
        table[j] = p->slots[i];
    }
    free(p->slots);
    p->slots = table;
    p->capacity = next;
}

lean_obj_res jllean_expr_find(b_lean_obj_arg e, uint64_t hash) {
    partition *p = &parts[(uint32_t)hash >> 24];
    if (!p->capacity) grow(p);
    size_t i = bucket(hash, p->capacity - 1);
    while (p->slots[i].expr) {
        if (p->slots[i].hash == (uint32_t)hash &&
            (p->slots[i].expr == e || lean_expr_eqv(p->slots[i].expr, e)))
            return lean_io_result_mk_ok(lean_box(p->slots[i].id + 1));
        i = (i + 1) & (p->capacity - 1);
    }
    return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res jllean_expr_insert(b_lean_obj_arg e, uint64_t hash) {
    if (count >= INT32_MAX)
        return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("expression index overflow")));
    partition *p = &parts[(uint32_t)hash >> 24];
    if (p->used * 4 >= p->capacity * 3) grow(p);
    ++p->used;
    size_t i = bucket(hash, p->capacity - 1);
    while (p->slots[i].expr) i = (i + 1) & (p->capacity - 1);
    lean_inc(e);
    p->slots[i] = (entry){e, hash, count};
    return lean_io_result_mk_ok(lean_box(count++));
}

// The other records use Lean's IO.println on the same stdout stream.
lean_obj_res jllean_write_app(b_lean_obj_arg id, b_lean_obj_arg fn, b_lean_obj_arg arg) {
    if (printf("{\"app\":{\"arg\":%zu,\"fn\":%zu},\"ie\":%zu}\n",
               lean_unbox(arg), lean_unbox(fn), lean_unbox(id)) < 0)
        return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("writing application failed")));
    return lean_io_result_mk_ok(lean_box(0));
}
