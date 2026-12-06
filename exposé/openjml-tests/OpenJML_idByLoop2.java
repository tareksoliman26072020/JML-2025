class OpenJML_idByLoop2 {
  /*@ normal_behavior
    @   requires true;
    @   assignable \nothing;
    @   ensures (0 < n ==> \result == n);
    @   ensures (0 >= n ==> \result == 0);
    @*/
  int idByLoop2 (int n) {
    int i = 0;
    //@ maintaining n>0 ==> 0 <= i && i <= n;
    //@ maintaining n<=0 ==> i == 0;
    //@ loop_assigns i;
    //@ decreases (n > 0 ? n : 0) - i;
    while(true) {
      if(i>=n) {
        break;
      }
      i++;
    }
    return i;
  }
}
