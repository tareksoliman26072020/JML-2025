class OpenJML_halving {
  /*@ normal_behavior
    @   requires true;
    @   assignable \nothing;
    @   ensures (0 < \old(n) ==> \result == \old(n) / 2 + \old(n) % 2);
    @   ensures (0 >= \old(n) ==> \result == 0);
    @*/
  int halving (int n) {
    int i = 0;
    //@ maintaining \old(n) <= 0 ==> i == 0;
    //@ maintaining \old(n) > 0 ==> 0 <= i && i <= n + 1;
    //@ maintaining 0 <= i && n + i == \old(n);
    //@ loop_assigns n, i;
    //@ decreases (i < n ? n - i : 0);
    while(i<n) {
      n--;
      i++;
    }
    return i;
  }
}
