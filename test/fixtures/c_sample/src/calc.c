#include "calc.h"

#define SQUARE(x) ((x) * (x))

static int64_t helper(int64_t a) { return a + 0; }

int64_t add(int64_t a, int64_t b) { return helper(a) + b; }

int64_t twice(int64_t a) {
  return add(a, a);
}

bool is_neg(int x) { return x < 0; }

double half(double x) { return x / 2; }

long square(long x) { return SQUARE(x); }

int shift(int a, int b) { return a << b; }

static int counter = 0;
int bump(void) { return ++counter; }

int add32(int a, int b) { return a + b; }
