-- Build strict expression trees and verify reassociation and constant folding.
import System.Environment

data Expr = Num !Int | Var | Add !Expr !Expr

build :: Int -> Int -> Expr
build 0 0 = Var
build 0 n = Num n
build d n = Add (build (d-1) (n+1)) (build (d-1) (max 0 (n-1)))

append :: Expr -> Expr -> Expr
append (Add a b) c = Add a (append b c)
append a b = Add a b

reassociate, simplify :: Expr -> Expr
reassociate (Add a b) = append (reassociate a) (reassociate b)
reassociate leaf = leaf
simplify (Add a b) = case (simplify a, simplify b) of
  (Num x, Num y) -> Num (x+y)
  (Num x, Add (Num y) z) -> Add (Num (x+y)) z
  (Num x, Add z (Num y)) -> Add (Num (x+y)) z
  (x,y) -> Add x y
simplify leaf = leaf

eval, leaves :: Expr -> Int
eval (Num n) = n
eval Var = 0
eval (Add a b) = eval a + eval b
leaves (Add a b) = leaves a + leaves b
leaves _ = 1

main :: IO ()
main = do
  [depth] <- getArgs
  let tree = build (read depth) 1
      before = eval tree
      after = simplify (reassociate tree)
  if eval after == before then print (before * 1000003 + leaves after)
                          else fail "fold changed evaluation"
