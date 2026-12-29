#include  "soc.h"

int a[] = {42, 7, 19, 3, 88, 1, 56};
#define N (sizeof(a) / sizeof(a[0]))


void print_array(int *v, int n)
{
    int i;
    for (i = 0; i < n; i++)
        printf("%d ", v[i]);
    printf("\n");
}

void sort(int *v, int n)
{
    int i, j, tmp;
    for (i = 0; i < n - 1; i++)
        for (j = 0; j < n - i - 1; j++)
            if (v[j] > v[j + 1])
            {
                tmp = v[j];
                v[j] = v[j + 1];
                v[j + 1] = tmp;
            }
}

int main(void)
{
    print_array(a, N);
    sort(a, N);
    print_array(a, N);
    return a[0];
}
