class OpenJML_original_idByLoop2 {
  /*@ normal_behavior
    @   requires true;
    @   assignable \nothing;
    @   ensures (0 < n ==> \result == n);
    @   ensures (0 >= n ==> \result == 0);
    @*/
  int idByLoop2 (int n) {
    int i = 0;
    //@ maintaining 0 <= i && i <= n;
    //@ loop_assigns i;
    //@ decreases n - i;
    while(true) {
      if(i>=n) {
        break;
      }
      i++;
    }
    return i;
  }
}
