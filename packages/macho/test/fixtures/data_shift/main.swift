// Exercises each way code and data refer to data whose address can shift.
protocol Shape { func area() -> Double }
struct Square: Shape { var side: Double; func area() -> Double { side * side } }
#if CHANGED
let pi = 3.0
#else
let pi = 3.14159
#endif
struct Circle: Shape { var r: Double; func area() -> Double { pi * r * r } }
final class Box { var shapes: [Shape] = [] }

// Globals: adrp+add / adrp+ldr / ldp of a 16-byte global.
var counter = 0
var pair: (Int, Int) = (1, 2)
let table: [StaticString] = ["alpha", "beta", "gamma", "delta"]

@inline(never) func pick(_ i: Int) -> Int {
  // Dense switch: a jump table (adr + ldrsw) in __TEXT,__const.
  switch i {
  case 0: return 11
  case 1: return 23
  case 2: return 37
  case 3: return 41
  case 4: return 53
  case 5: return 67
  case 6: return 71
  default: return 0
  }
}

@main struct App {
  static func main() {
    counter += 1
    pair.0 += pair.1
    let box = Box()
    box.shapes = [Square(side: 2), Circle(r: 1)]
    var total = 0.0
    for s in box.shapes { total += s.area() }
    print(table[counter % 4], pick(counter), pair, total, Mirror(reflecting: Square(side: 1)).children.count)
  }
}
