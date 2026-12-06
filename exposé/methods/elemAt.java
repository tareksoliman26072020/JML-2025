public int elemAt(int[] arr, int pos) throws Exception {
    if (arr.length <= pos) {
        throw new Exception("not found");
    }
    return arr[pos];
}
