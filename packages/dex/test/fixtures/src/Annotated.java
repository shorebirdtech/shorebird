// Fixture source. Exercises annotations on a class, field, method and
// parameter, several kinds of annotation element, static field initial values,
// an interface, a try/catch and strings outside ASCII.
import java.lang.annotation.ElementType;
import java.lang.annotation.Retention;
import java.lang.annotation.RetentionPolicy;

@Retention(RetentionPolicy.RUNTIME)
@interface Tag {
  String value();
}

@Retention(RetentionPolicy.RUNTIME)
@interface Everything {
  String text();
  int number();
  boolean flag();
  Class<?> type();
  ElementType choice();
  Tag nested();
  int[] numbers();
}

@Everything(
    text = "class",
    number = -5,
    flag = true,
    type = Runnable.class,
    choice = ElementType.FIELD,
    nested = @Tag("inner"),
    numbers = {1, 300, -70000})
public class Annotated implements Runnable {
  static final byte BYTE = 7;
  static final short SHORT = -300;
  static final char CHAR = 'A';
  static final int INT = -70000;
  static final long LONG = 1L << 40;
  static final float FLOAT = 1.5f;
  static final double DOUBLE = -2.5;
  static final boolean BOOLEAN = true;
  static final String STRING = "caf\u00e9 \u20ac5";
  // d8 writes values only up to the last one that is not a default, in name
  // order, so this name has to sort first for its null to be written.
  static Object ABSENT;

  @Tag("on field")
  int field;

  @Tag("on method")
  public void run() {}

  void parameters(int plain, @Tag("on parameter") String tagged) {}

  int caught(String text) {
    try {
      return Integer.parseInt(text);
    } catch (NumberFormatException e) {
      return -1;
    }
  }

  // The anonymous class carries an EnclosingMethod annotation, whose value is
  // a method reference.
  Runnable enclosing() {
    return new Runnable() {
      public void run() {}
    };
  }
}
