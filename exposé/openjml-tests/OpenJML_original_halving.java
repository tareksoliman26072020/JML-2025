class OpenJML_original_halving {
  /*@ normal_behavior
    @   requires true;
    @   assignable \nothing;
    @   ensures (0 < \old(n) ==> n <= \result <= n + 1);
    @   ensures (0 >= \old(n) ==> \result == 0);
    @*/
  int halving (int n) {
    int i = 0;
    //@ maintaining 0 <= i && i <= n;
    //@ maintaining i <= n && n <= \old(n);
    //@ loop_assigns n, i;
    //@ decreases n - i;
    while(i<n) {
      n--;
      i++;
    }
    return i;
  }
}
