-- Differentiate x^x and simplify every addition and multiplication.
import System.Environment

data Op = Add | Mul deriving Eq
data Expr = Num !Int | X | Bin !Op !Expr !Expr | Pow !Expr !Expr | Ln !Expr

combine :: Op -> Expr -> Expr -> Expr
combine op a b = case (a,b) of
  (Num x, Num y) -> Num (if op == Add then x+y else x*y)
  (Num 0, _) | op == Mul -> Num 0
  (_, Num 0) | op == Mul -> Num 0
  (Num x, _) | x == identity -> b
  (_, Num x) | x == identity -> a
  (_, Num _) -> f b a
  (Num _, Bin o n@(Num _) y) | o == op -> f (f a n) y
  (_, Bin o n@(Num _) y) | o == op -> f n (f a y)
  (Bin o x y, _) | o == op -> f x (f y b)
  _ -> Bin op a b
  where f = combine op
        identity = if op == Add then 0 else 1

add, mul :: Expr -> Expr -> Expr
add = combine Add
mul = combine Mul

diff :: Expr -> Expr
diff (Num _) = Num 0
diff X = Num 1
diff (Ln f) = mul (diff f) (Pow f (Num (-1)))
diff (Bin Add f g) = add (diff f) (diff g)
diff (Bin Mul f g) = add (mul f (diff g)) (mul g (diff f))
diff e@(Pow f g) = mul e (add (mul (mul g (diff f)) (Pow f (Num (-1))))
                               (mul (Ln f) (diff g)))

leaves :: Expr -> Int
leaves (Bin _ a b) = leaves a + leaves b
leaves (Pow a b) = leaves a + leaves b
leaves (Ln a) = leaves a
leaves _ = 1

main :: IO ()
main = do
  [degree] <- getArgs
  print (leaves (iterate diff (Pow X X) !! read degree))
