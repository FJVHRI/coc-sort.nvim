/*
 * nvim-coc-lite ranking daemon -- the "second process" half of the coc model.
 *
 * Neovim never links against this and never shares memory with it: the editor
 * spawns this binary once (vim.fn.jobstart) and talks to it over stdin/stdout.
 * A crash here cannot take the editor down, and ranking never runs inside
 * Neovim's main loop.
 *
 * Protocol (one command per line, TAB separated, LF terminated):
 *
 *   P <priority> <bonus> <sort_key> <match_text>   add a candidate to the pool
 *   E                                              publish the pool
 *   Q <id> <max_items> <input>                     rank the pool against input
 *
 *   R <id> <count>                                 result header
 *   I <row_index>                                  one row index, <count> times
 *   X <id> <message>                               error for that request
 *
 * Every response is flushed immediately so the editor is not left waiting on a
 * stdio buffer.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

typedef struct {
    const char *text;
    int text_len;
    int priority;
    double bonus;
    const char *sort;
    int sort_len;
} row_t;

typedef struct {
    row_t *rows;
    int count;
    int capacity;
    char *arena;
    size_t arena_used;
    size_t arena_capacity;
} pool_t;

/* Two pools: one being filled, one being queried. Publishing swaps them, and
 * the old one is emptied only after the swap -- so a query in flight in a
 * worker thread could never see a half-written pool. */
static pool_t g_fill;
static pool_t g_live;

static int ensure_rows(pool_t *p, int need)
{
    if (need <= p->capacity) return 1;
    int capacity = p->capacity ? p->capacity : 1024;
    while (capacity < need) capacity *= 2;
    row_t *rows = (row_t *)realloc(p->rows, (size_t)capacity * sizeof(row_t));
    if (!rows) return 0;
    p->rows = rows;
    p->capacity = capacity;
    return 1;
}

static const char *intern(pool_t *p, const char *s, int len)
{
    if (len < 0) len = 0;
    size_t need = (size_t)len + 1;
    if (p->arena_used + need > p->arena_capacity) {
        size_t capacity = p->arena_capacity ? p->arena_capacity : 65536;
        while (p->arena_used + need > capacity) capacity *= 2;
        char *arena = (char *)realloc(p->arena, capacity);
        if (!arena) return NULL;
        p->arena = arena;
        p->arena_capacity = capacity;
    }
    char *at = p->arena + p->arena_used;
    if (len > 0) memcpy(at, s, (size_t)len);
    at[len] = '\0';
    p->arena_used += need;
    return at;
}

/* --------------------------------------------------------------- scoring --- */

static int at_boundary(const char *t, int index)
{
    if (index <= 1) return 1;
    char prev = t[index - 1];
    int prev_word = (prev >= 'a' && prev <= 'z') || (prev >= 'A' && prev <= 'Z')
        || (prev >= '0' && prev <= '9');
    if (!prev_word || prev == '_') return 1;
    char cur = t[index];
    return (cur >= 'A' && cur <= 'Z' && prev >= 'a' && prev <= 'z');
}

static int score_row(const char *text, int tlen, const char *input, int ilen, double *cost_out)
{
    if (ilen == 0) { *cost_out = 0.0; return 0; }
    if (tlen >= ilen && memcmp(text, input, (size_t)ilen) == 0) {
        *cost_out = (double)(tlen - ilen);
        return 0;
    }
    int pos = 0, last = -1;
    double cost = 0.0;
    for (int i = 0; i < ilen; i++) {
        int found = -1;
        for (int j = pos; j < tlen; j++) {
            if (text[j] == input[i]) { found = j; break; }
        }
        if (found < 0) return -1;
        cost += (double)(found - pos);
        if (found == last + 1 && i > 0) cost -= 0.5;
        if (at_boundary(text, found)) cost -= 1.0;
        last = found;
        pos = found + 1;
    }
    if (last == 0) cost -= 1.0;
    if (cost < 0.0) cost = 0.0;
    *cost_out = cost;
    return 1;
}

typedef struct {
    int index;
    int tier;
    double effective;
    int priority;
    const char *sort;
    int sort_len;
} cand_t;

static int cmp_cand(const void *a, const void *b)
{
    const cand_t *x = (const cand_t *)a;
    const cand_t *y = (const cand_t *)b;
    if (x->tier != y->tier) return x->tier < y->tier ? -1 : 1;
    if (x->effective != y->effective) return x->effective < y->effective ? -1 : 1;
    if (x->priority != y->priority) return x->priority > y->priority ? -1 : 1;
    int n = x->sort_len < y->sort_len ? x->sort_len : y->sort_len;
    int c = n > 0 ? memcmp(x->sort, y->sort, (size_t)n) : 0;
    if (c != 0) return c;
    if (x->sort_len != y->sort_len) return x->sort_len < y->sort_len ? -1 : 1;
    return x->index < y->index ? -1 : 1;
}

/* --------------------------------------------------------------- commands -- */

static void cmd_publish(void)
{
    pool_t tmp = g_live;
    g_live = g_fill;
    g_fill = tmp;
    g_fill.count = 0;
    g_fill.arena_used = 0;
}

static char *g_rest = NULL;

/* Split a line on TAB into at most `count` fields; whatever follows the last
 * requested field is left in g_rest (the match text may contain spaces).
 * Returns the number of fields found. */
static int split_fields(char *line, char **fields, int count)
{
    int seen = 0;
    char *cursor = line;
    while (seen < count) {
        fields[seen++] = cursor;
        char *tab = strchr(cursor, '\t');
        if (!tab) { g_rest = cursor + strlen(cursor); return seen; }
        *tab = '\0';
        cursor = tab + 1;
    }
    g_rest = cursor;
    return seen;
}

static const char *field(char **fields, int seen, int index)
{
    return seen > index ? fields[index] : "";
}

static void cmd_add(char *line)
{
    /* P <priority> <bonus> <sort> <text> */
    char *fields[4] = { NULL, NULL, NULL, NULL };
    int seen = split_fields(line, fields, 4);
    if (seen < 1) return;
    const char *sort_s = field(fields, seen, 3);
    const char *text_s = g_rest ? g_rest : "";
    if (!ensure_rows(&g_fill, g_fill.count + 1)) return;
    const char *text = intern(&g_fill, text_s, (int)strlen(text_s));
    const char *sort = intern(&g_fill, sort_s, (int)strlen(sort_s));
    if (!text || !sort) return;
    int index = g_fill.count++;
    g_fill.rows[index].text = text;
    g_fill.rows[index].text_len = (int)strlen(text);
    g_fill.rows[index].priority = atoi(field(fields, seen, 1));
    g_fill.rows[index].bonus = atof(field(fields, seen, 2));
    g_fill.rows[index].sort = sort;
    g_fill.rows[index].sort_len = (int)strlen(sort);
}

static void cmd_query(char *line)
{
    /* Q <id> <max_items> <input> */
    char *fields[4] = { NULL, NULL, NULL, NULL };
    int seen = split_fields(line, fields, 4);
    int id = atoi(field(fields, seen, 1));
    int max_items = atoi(field(fields, seen, 2));
    const char *input = field(fields, seen, 3);
    if (max_items <= 0) max_items = 100;

    int total = g_live.count;
    cand_t *cands = (cand_t *)calloc((size_t)(total > 0 ? total : 1), sizeof(cand_t));
    if (!cands) { printf("X\t%d\tout of memory\n", id); fflush(stdout); return; }

    int ilen = (int)strlen(input);
    int found = 0;
    for (int i = 0; i < total; i++) {
        double cost = 0.0;
        int tier = score_row(g_live.rows[i].text, g_live.rows[i].text_len, input, ilen, &cost);
        if (tier < 0) continue;
        cands[found].index = i;
        cands[found].tier = tier;
        cands[found].effective = cost - g_live.rows[i].bonus;
        cands[found].priority = g_live.rows[i].priority;
        cands[found].sort = g_live.rows[i].sort;
        cands[found].sort_len = g_live.rows[i].sort_len;
        found++;
    }
    if (found > 1) qsort(cands, (size_t)found, sizeof(cand_t), cmp_cand);
    if (found > max_items) found = max_items;

    printf("R\t%d\t%d\n", id, found);
    for (int i = 0; i < found; i++) printf("I\t%d\n", cands[i].index);
    fflush(stdout);
    free(cands);
}

int main(void)
{
    char *line = NULL;
    size_t capacity = 0;
    ssize_t length;

    /* Line buffered would be enough, but be explicit: a response that sits in a
     * stdio buffer is indistinguishable from a hung daemon. */
    setvbuf(stdout, NULL, _IOLBF, 0);

    while ((length = getline(&line, &capacity, stdin)) != -1) {
        while (length > 0 && (line[length - 1] == '\n' || line[length - 1] == '\r')) {
            line[--length] = '\0';
        }
        if (length == 0) continue;
        if (line[0] == 'P' && (line[1] == '\t' || line[1] == '\0')) cmd_add(line);
        else if (line[0] == 'E') cmd_publish();
        else if (line[0] == 'Q' && (line[1] == '\t' || line[1] == '\0')) cmd_query(line);
        else if (line[0] == 'X') break; /* editor asked us to stop */
    }
    free(line);
    free(g_fill.rows);
    free(g_fill.arena);
    free(g_live.rows);
    free(g_live.arena);
    return 0;
}
