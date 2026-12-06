public class OpenJML_idByLoop {
  /*@ normal_behavior
    @   requires true;
    @   assignable \nothing;
    @   ensures (0 < n ==> \result == n);
    @   ensures (0 >= n ==> \result == 0);
    @*/
  int idByLoop (int n) {
    int i = 0;
    //@ maintaining n>0 ==> 0 <= i && i <= n;
    //@ maintaining n <= 0 ==> i == 0;
    //@ loop_assigns i;
    //@ decreases n - i;
    while(i<n) {
      i++;
    }
    return i;
  }
}

