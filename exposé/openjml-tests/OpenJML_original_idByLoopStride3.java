public class OpenJML_original_idByLoopStride3 {
  /*@ normal_behavior
    @   requires true;
    @   assignable \nothing;
    @   ensures (0 < n ==> n <= \result <= n + 2);
    @   ensures (0 >= n ==> \result == 0);
    @*/
  int idByLoopStride3 (int n) {
    int i = 0;
    //@ maintaining 0 <= i && i <= n + 2;
    //@ maintaining i % 3 == 0;
    //@ loop_assigns i;
    //@ decreases (n + 2) - i;
    while(i<n) {
      i+=3;
    }
    return i;
  }
}

