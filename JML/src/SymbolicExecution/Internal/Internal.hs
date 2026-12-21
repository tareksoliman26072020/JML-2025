{-# Language LambdaCase, MultiWayIf #-}
module SymbolicExecution.Internal.Internal where

import SymbolicExecution.Types
import qualified SymbolicExecution.Logs.Log as Log
import qualified SymbolicExecution.Logs.PrettyPrint as Log.PP
import Control.Monad.Reader
import Control.Monad.State
import Control.Monad.Except
import Control.Monad.Writer
import qualified CFG.Types as CFGT
import qualified CFG.Internal as CFG (getPathToScope)
import qualified Parser.Types as AST
import Text.Printf (printf)
import Control.Applicative (Alternative(empty),asum,(<|>))
import qualified Data.Map as Map
import Prelude hiding (negate)
import Data.List (nub,find,foldl',intercalate,(\\),groupBy,sortOn)
import Control.Monad (forM_, foldM_)
import Data.Functor (($>))
import Data.Maybe (catMaybes,isNothing,fromJust)

------------------------------
------------------------------
------------------------------

yellow :: String -> String
yellow = printf "\ESC[1;33m%s\ESC[m"

cyan :: String -> String
cyan = printf "\ESC[1;36m%s\ESC[m"

green :: String -> String
green = printf "\ESC[1;32m%s\ESC[m"

toSymBinOp :: AST.BinOp -> SymBinOp
toSymBinOp = \case
  AST.Plus -> Add
  AST.Mult -> Mul
  AST.Minus -> Sub
  AST.Div -> Div
  AST.Less -> Lt
  AST.LessEq -> Le
  AST.Greater -> Gt
  AST.GreaterEq -> Ge
  AST.Eq -> Eq
  AST.Neq -> Neq
  AST.And -> And
  AST.Or -> Or
  AST.Mod -> Mod
  _ -> error "toSymBinOp ~~> TODO"

fromSymBinOp :: SymBinOp -> AST.BinOp
fromSymBinOp = \case
  Add -> AST.Plus
  Mul -> AST.Mult
  Sub -> AST.Minus
  Div -> AST.Div
  _   -> error "fromSymBinOp ~~> TODO"

isArithmeticOperator :: SymBinOp -> Bool
isArithmeticOperator op = elem op [Add, Sub, Mul, Div, Mod]

isBooleanOperator :: SymBinOp -> Bool
isBooleanOperator = flip elem [Eq, Neq, Lt, Le, Gt, Ge, And, Or]

isFormalParameter :: SymExpr -> SymStateEnv -> Bool
isFormalParameter symExpr ma = case symExpr of
  SymVar _ varName _ -> hasFormalParameter varName ma
  _ -> False

isGlobalVariable :: SymExpr -> SymStateEnv -> Bool
isGlobalVariable symExpr ma = case symExpr of
  SymVar _ varName _ -> hasGlobalVariable varName ma
  _ -> False

-- a sign that a global variable exists is that
-- it either exists in SGlobalVars,
-- or it does not exist in both SFormalParms or in SVarBindings
isGlobalVariable2 :: String -> SymStateEnv -> Bool
isGlobalVariable2 varName ma = isGlobalVariable3
  (Map.lookup GlobalVars ma,Map.lookup FormalParms ma,Map.lookup VarBindings ma)
  varName

isGlobalVariable3 :: (Maybe SymExpr,Maybe SymExpr,Maybe SymExpr) -> String -> Bool
isGlobalVariable3 tu{-@(globals,formals,locals)-} varName =
  let isGlobal s = varName `elem` s
      isNotFormal s = varName `notElem` s
      isNotLocal s = varName `Map.notMember` s
  in case tu of
    (Nothing,Nothing,Nothing) -> False
    (Just (SGlobalVars globals),Nothing,Nothing)
      -> isGlobal globals
    (Nothing,Just (SFormalParms formals),Nothing)
      -> isNotFormal formals
    (Nothing,Nothing,Just (SVarBindings bindings))
      -> isNotLocal bindings
    (Nothing,Just (SFormalParms formals),Just (SVarBindings bindings))
      -> isNotFormal formals && isNotLocal bindings
    (Just (SGlobalVars globals),Nothing,Just (SVarBindings bindings))
      -> isGlobal globals || isNotLocal bindings
    (Just (SGlobalVars globals),Just (SFormalParms formals),Nothing)
      -> isGlobal globals || isNotFormal formals
    (Just (SGlobalVars globals),Just (SFormalParms formals),Just (SVarBindings bindings))
      -> isGlobal globals || (isNotFormal formals && isNotLocal bindings)

isLocalVar :: String -> SymStateEnv -> Bool
isLocalVar vn env = case Map.lookup VarBindings env of
  Nothing -> False
  Just (SVarBindings ma) -> case Map.lookup vn ma of
    Nothing -> False
    Just _ -> True

-- type SymReason = ([(CFGT.Kind,CFGT.ScopeRange)],Int)
hasForReason :: [SymReason] -> Bool
hasForReason = \case
  [] -> False
  ((li,_) : _) -> case li of
    [] -> error "hasForReason ==> won't happen"
    ((CFGT.For,_) : _) -> True
    _ -> False

hasIfReason :: [SymReason] -> Bool
hasIfReason = \case
  [] -> False
  ((li,_) : _) -> case li of
    [] -> error "hasIfReason ==> won't happen"
    ((CFGT.If,_) : _) -> True
    _ -> False

alterList :: Eq a => (Maybe a -> Maybe a) -> a -> [a] -> [a]
alterList f elm li
  | elm `elem` li = flip concatMap li $ \n ->
      if n==elm then fun (Just elm)
      else [n]
  | otherwise = li ++ fun Nothing
  where
  fun m = case f m of
    Nothing -> []
    Just newElm -> [newElm]

list :: b -> ([a] -> b) -> [a] -> b
list whenEmpty whenNotEmpty li
  | null li = whenEmpty
  | otherwise = whenNotEmpty li

hasFormalParameter :: String -> SymStateEnv -> Bool
hasFormalParameter varName ma = case Map.lookup FormalParms ma of
  Nothing -> False
  Just (SFormalParms li) -> varName `elem` li

hasGlobalVariable :: String -> SymStateEnv -> Bool
hasGlobalVariable varName ma = case Map.lookup GlobalVars ma of
  Nothing -> False
  Just (SGlobalVars li) -> varName `elem` li

nodeHasGlobalVar :: SymStateEnv -> CFGT.Node -> Bool
nodeHasGlobalVar ma = \case
  CFGT.Node _ (CFGT.Statement stmt) _ ->
    let varNames = AST.getVarNames (AST.getStatementExpression stmt)
    in any (\vn -> isGlobalVariable2 vn ma) varNames
  CFGT.Node _ (CFGT.BooleanExpression CFGT.For mExpr) _ ->
    let mVarNames = fmap AST.getVarNames mExpr
    in process_mVarNames mVarNames
  CFGT.Node _ (CFGT.ForStep mStmt) _ ->
    let mVarNames :: Maybe [String]
        mVarNames = fmap (AST.getVarNames . AST.getStatementExpression) mStmt
    in process_mVarNames mVarNames
  node -> error $ "TODO: nodeHasGlobalVar: " ++ show node
  where
  process_mVarNames :: Maybe [String] -> Bool
  process_mVarNames = maybe False (\varNames -> any (\vn -> isGlobalVariable2 vn ma) varNames)

nodeHasFormalParm :: SymStateEnv -> CFGT.Node -> Bool
nodeHasFormalParm ma = \case
  CFGT.Node _ (CFGT.Statement stmt) _ ->
    let varNames = AST.getVarNames (AST.getStatementExpression stmt)
    in any (\vn -> hasFormalParameter vn ma) varNames
  CFGT.Node _ (CFGT.BooleanExpression CFGT.For mExpr) _ ->
    let mVarNames = fmap AST.getVarNames mExpr
    in process_mVarNames mVarNames
  CFGT.Node _ (CFGT.ForStep mStmt) _ ->
    let mVarNames :: Maybe [String]
        mVarNames = fmap (AST.getVarNames . AST.getStatementExpression) mStmt
    in process_mVarNames mVarNames
  node -> error $ "TODO: nodeHasLocalParm: " ++ show node
  where
  process_mVarNames :: Maybe [String] -> Bool
  process_mVarNames = maybe False (\varNames -> any (\vn -> hasFormalParameter vn ma) varNames)

recordFormalParm :: String -> SymStateEnv -> SymStateEnv
recordFormalParm varName ma =
  let lookingup = Map.lookup FormalParms ma
  in case lookingup of
       Nothing -> Map.insert FormalParms (SFormalParms [varName]) ma
       Just (SFormalParms li)
         | varName `elem` li -> ma
         | otherwise -> Map.insert FormalParms (SFormalParms $ li ++ [varName]) ma

recordGlobalVar :: String -> SymStateEnv -> SymStateEnv
recordGlobalVar varName ma =
  case Map.lookup GlobalVars ma of
    Nothing -> Map.insert GlobalVars (SGlobalVars [varName]) ma
    Just (SGlobalVars li)
      | varName `elem` li -> ma
      | otherwise -> Map.insert GlobalVars (SGlobalVars $ li ++ [varName]) ma

isSymInt :: SymExpr -> Bool
isSymInt = \case
  SymInt _ -> True
  _        -> False

isSymDouble :: SymExpr -> Bool
isSymDouble = \case
  SymDouble _ -> True
  _           -> False

isSymFloat :: SymExpr -> Bool
isSymFloat = \case
  SymFloat _ -> True
  _          -> False

isSymString :: SymExpr -> Bool
isSymString = \case
  SymString _ -> True
  SymVar String _ _ -> True
  SBin sExpr1 op sExpr2 ->
    all isSymString [sExpr1, sExpr2] && op == Add
  _ -> False

isSymVar :: SymExpr -> Bool
isSymVar = \case
  SymVar _ _ _ -> True
  _ -> False

isConstant :: SymExpr -> Bool
isConstant = \case
  SymVar _ _ _ -> False
  SymPreScope _ _ -> False
  SymNum _ -> True
  SymInt _ -> True
  SymDouble _ -> True
  SymFloat _ -> True
  SBool _ -> True
  SymString _ -> True
  SBin symExpr1 _ symExpr2 -> all isConstant [symExpr1,symExpr2]
  SNot symExpr -> isConstant symExpr
  SIte2 ifSymExpr thenSymExpr elseSymExpr -> all isConstant [ifSymExpr,thenSymExpr,elseSymExpr]
  SymNull _ -> True
  _ -> False

isSObjAcc :: SymExpr -> Bool
isSObjAcc symExpr = let
  loc = "SymbolicExecution.Internal.Internal.isObjAcc" in
  case symExpr of
    SObjAcc _ -> True
    _ -> False

-- `isSymVar2` returns True
-- 1) if the SymExpr is SymVar
-- 2) and if the given SymType matches the SymType of that SymVar
isSymVar2 :: SymExpr -> SymType -> Bool
isSymVar2 (SymVar t _ _) symType = t == symType
isSymVar2 _ _ = False

isSymUnknown :: SymExpr -> Bool
isSymUnknown = \case
  SymUnknown _ _ -> True
  _ -> False

hasSymUnknown :: SymExpr -> Bool
hasSymUnknown sExpr = let
  loc = "SymbolicExecution.Internal.Internal.hasSymUnknown"
  logContents = [("sExpr",show sExpr)] in case sExpr of
  SBin symExpr1 _ symExpr2 -> any hasSymUnknown [symExpr1,symExpr2]
  SNot symExpr -> hasSymUnknown symExpr
  SymVar _ _ _ -> False
  SymInt _ -> False
  SymString _ -> False
  SBool _ -> False
  SymNull _ -> False
  SArrayIndexAccess _ _ (_,symExpr) -> hasSymUnknown symExpr
  SymUnknown _ _ -> True
  SymArray _ _ symExprs -> any hasSymUnknown symExprs
  symExpr -> error $ constructErrorMsg loc "TODO" logContents

hasSymVar :: SymExpr -> Bool
hasSymVar sExpr = let
  loc = "SymbolicExecution.Internal.Internal.hasSymVar"
  logContents = [("sExpr",show sExpr)] in case sExpr of
  SBin symExpr1 _ symExpr2 -> any hasSymVar [symExpr1,symExpr2]
  SNot symExpr -> hasSymVar symExpr
  SymVar _ _ _ -> True
  SymInt _ -> False
  SymString _ -> False
  SBool _ -> False
  SymNull _ -> False
  SArrayIndexAccess _ _ (_,symExpr) -> hasSymVar symExpr
  SymUnknown (_,symExpr) _ -> hasSymVar symExpr
  SObjAcc _ -> False
  SymArray _ _ symExprs -> any hasSymVar symExprs
  --SIte condExpr ifEnv maybe_elseEnv -> condExpr
  symExpr -> error $ constructErrorMsg loc "TODO" logContents

isSymFun :: SymExpr -> Bool
isSymFun = \case
  SymFun _ _ -> True
  _ -> False

isVar :: SymExpr -> Bool
isVar = \case
  SymNum _ -> False
  SymInt _ -> False
  SymDouble _ -> False
  SymFloat _ -> False
  SBool _ -> False
  SymString _ -> False
  SymPreScope _ _ -> True
  SBin expr1 _ expr2 -> any isVar [expr1,expr2]
  SNot expr -> isVar expr
  SymVar _ _ _ -> True
  SymUnknown _ _ -> True
  SObjAcc _ -> True
  SymFun _ symExpr -> isVar symExpr
  SArrayIndexAccess _ _ _ -> True
  expr -> error $ "TODO: isVar: " ++ show expr

isArray :: SymExpr -> Bool
isArray = \case
  SymArray _ _ _ -> True
  SymVar (Array _) _ _ -> True
  _ -> False

getSymUnknownReasons :: SymExpr -> [SymReason]
getSymUnknownReasons = \case
  SymUnknown _ reasons -> reasons
  symExpr -> error $ "getSymUnknownReasons ==> won't happen ==> " ++ show symExpr

getScopeRangesFromSymReason :: SymReason -> [CFGT.ScopeRange]
getScopeRangesFromSymReason (li,_) = [scopeRange | (_,scopeRange) <- li]

-- get SymType via AST.Type
toSymType1 :: AST.Type AST.Types -> SymType
toSymType1 = \case
  AST.BuiltInType t -> case t of
    AST.Int     -> Int
    AST.Void    -> Void
    AST.String  -> String
    AST.Boolean -> Bool
    AST.Double  -> Double
    AST.Float   -> Float
    _           -> error $ "toSymType1 ==> TODO ==> " ++ show t

-- ArrayType {baseType :: Type a}
  AST.ArrayType t ->
    let rec = toSymType1 t
    in Array rec
  AST.AnyType "String" _ -> String
  e -> error $ "TODO: toSymType1: " ++ show e

arrayElementSymType :: SymType -> SymType
arrayElementSymType = \case
  Array t -> t
  t -> t

-- get SymType via SymExpr
toSymType2 :: SymExpr -> SymType
toSymType2 expr = let
  loc = "SymbolicExecution.Internal.Internal.toSymType2" in case expr of
  SymInt _ -> Int
  SymDouble _ -> Double
  SymFloat _ -> Float
  SBool _ -> Bool
  SymNull t -> t
  SymVar t _ _ -> t
  SymPreScope _ (t,_) -> t
  SObjAcc li -> case li of
    [_,"length"] -> Int
    _ -> error $ "TODO1: toSymType2 ==> " ++ show (SObjAcc li)
  (SymUnknown (_,expr) _) -> toSymType2 expr
  SBin a op b
    | isBooleanOperator op -> Bool
    | otherwise -> pick_known_symType (toSymType2 a,toSymType2 b)
  SymNum _ -> UnknownNumSymType
  SymString _ -> String
  SException symType _ _ -> symType
  SymArray mt _ li -> case maybe [] ((: []) . id) mt ++ map toSymType2 li of
    [] -> error $ constructErrorMsg loc "TODO2" [
      ("mt",show mt),
      ("li",show li)]
    aList -> Array $ pick_known_symType2 aList{-
  SymArray mt _ li -> Array $
    pick_known_symType2 $ maybe [] ((: []) . id) mt ++ map toSymType2 li-}
  SymFun t symExpr
    | t == ToString -> String
    | otherwise -> toSymType2 symExpr
  SArrayIndexAccess (Array arrElemType) _ _ -> arrElemType
  SArrayIndexAccess arrType _ _ -> error $ "TODO3: toSymType2 ==> Why is this not of Array Type?: " ++ show arrType
  --SLoopFailure (SR {branchStart = 2, branchEnd = 6}) 20
  _ -> error $ "TODO4: toSymType2 ==> " ++ show expr

pick_known_symType :: (SymType,SymType) -> SymType
pick_known_symType = \case
  -- 2 unknown nums
  (UnknownNumSymType,UnknownNumSymType) -> UnknownNumSymType
  -- 2 unknown global
  (UnknownGlobalVarSymType,UnknownGlobalVarSymType) -> UnknownGlobalVarSymType
  -- unknown num + unknown global
  (UnknownGlobalVarSymType,UnknownNumSymType) -> UnknownNumSymType
  (UnknownNumSymType,UnknownGlobalVarSymType) -> UnknownNumSymType
  -- unknown + known
  (UnknownGlobalVarSymType,symType) -> symType
  (symType,UnknownGlobalVarSymType) -> symType
  (UnknownNumSymType,symType) -> symType
  (symType,UnknownNumSymType) -> symType
  (s1,_) -> s1

pick_known_symType2 :: [SymType] -> SymType
pick_known_symType2 = \case
  [] -> error "pick_known_symType2 ==> won't happen"
  [t] -> t
  (t1 : t2 : rest) -> pick_known_symType2 $ pick_known_symType (t1,t2) : rest

toSymExpr :: SymType -> AST.Expression -> SymExpr
toSymExpr theType expr = let
  loc = "SymbolicExecution.Internal.Internal.toSymExpr"
  fun_error :: Int -> a
  fun_error num = error $ printf
    "TODO%d in %s ==>\n\
    \  1) theType: %s\n\
    \  2) expr: %s" num loc
    (show theType)
    (show expr) in case expr of
  AST.NumberLiteral num -> SymNum num
  AST.BoolLiteral bool -> SBool bool
  AST.StringLiteral str -> SymString str
  AST.BinOpExpr expr1 binOp expr2 -> let
    symExpr1 = toSymExpr theType expr1
    symBinOp = toSymBinOp binOp
    symExpr2 = toSymExpr theType expr2
    in SBin symExpr1 symBinOp symExpr2
  AST.VarExpr maybeVarType varObjs vn
    | null varObjs -> let
        theType0 = maybe theType toSymType1 maybeVarType
        in if
          | theType `isInstanceOf` theType0 -> SymVar theType vn []
          | otherwise -> fun_error 1
    | otherwise -> SObjAcc $ varObjs ++ [vn]
  AST.ArrayCallExpr arrName_expr maybe_index -> let
    arrType = Array theType
    arrName_symExpr = toSymExpr arrType arrName_expr in
    case maybe_index of
      Nothing -> fun_error 2
      Just index -> let
        indexVars = AST.getArrayIndexVarNames index in
        case arrName_symExpr of
          SymVar _ arrName _ -> SArrayIndexAccess arrType arrName
            (indexVars,toSymExpr theType index)
          _ -> fun_error 3
  AST.Null -> SymNull theType
  _ -> fun_error 4

getReturnSymExpr :: SymStateEnv -> Maybe SymExpr
getReturnSymExpr env = let
  loc = "SymbolicExecution.Internal.Internal.getReturnSymExpr"
  filtering = Map.filterWithKey f env
  f = \case
    Return _ -> const True
    _        -> const False
  in case Map.size filtering of
       1 -> case Map.toList filtering of
         [(_,x)] -> Just x 
       0 -> Nothing
       _ -> error $ constructErrorMsg loc "TODO" [
         ("env",show env),
         ("filtering",show filtering)]

hasReturn :: SymStateEnv -> Bool
hasReturn env = Map.foldrWithKey (\k _ acc -> acc || case k of
  Return _ -> True
  _        -> False) False env

is_ER_Return :: ExecutionResult -> Bool
is_ER_Return = \case
  ER_Return _   -> True
  ER_ReturnVoid -> True
  ER_Summary _ er -> is_ER_Return er
  _             -> False

hasReturn_ers :: [ExecutionResult] -> Bool
hasReturn_ers = any hasReturn3

hasReturn3 :: ExecutionResult -> Bool
hasReturn3 = \case
  ER_Return _ -> True
  ER_ReturnVoid -> True
  ER_IfExpr _ _ (_,ifErs) (_,elseErs) -> any hasReturn3 (ifErs ++ elseErs)
  ER_Summary _ er -> hasReturn3 er
  _ -> False

get_inner_ers :: ExecutionResult -> [ExecutionResult]
get_inner_ers er = let
  loc = "SymbolicExecution.Internal.Internal.get_inner_ers"
  logContents = [("er",show er)] in case getSummarized_er er of
  ER_IfExpr _ _ (_,if_Ers) (_,else_Ers) -> if_Ers ++ else_Ers
  _ -> []

-- a list of ER_Summary is passed
-- and the coordinates of the ER_Return is returned
getReturnsCoors :: [ExecutionResult] -> [[CFGT.Node_Coor]]
getReturnsCoors ers = case ers of
  [] -> []
  (er : rest) -> case er of
    ER_Summary coor er
      | is_ER_Return er -> [[coor]]
    ER_Summary _ inner_er
      | hasReturn3 inner_er ->
          getReturnsCoors [inner_er] ++ getReturnsCoors rest
      | otherwise -> getReturnsCoors rest
    ER_IfExpr _ _ (_,ifErs) (_,elseErs) -> case (any hasReturn3 ifErs,any hasReturn3 elseErs) of
      (True,True)   -> getReturnsCoors ifErs ++ getReturnsCoors elseErs ++ getReturnsCoors rest
      (True,False)  -> getReturnsCoors ifErs ++ getReturnsCoors rest
      (False,True)  -> getReturnsCoors elseErs ++ getReturnsCoors rest
      (False,False) -> getReturnsCoors rest
    _ -> getReturnsCoors rest

hasBreak :: SymStateEnv -> Bool
hasBreak = Map.member Break

hasBreak_ers :: [ExecutionResult] -> Bool
hasBreak_ers = any $ \case
  ER_Break -> True
  ER_Summary _ er -> hasBreak_ers [er]
  ER_IfExpr _ _ (_,ifErs) (_,elseErs) -> hasBreak_ers $ ifErs ++ elseErs
  _ -> False

-- receives the coordinates of a node, and returns the scope it resides in.
getNodeCoorScopeEnv :: CFGT.Node_Coor -> Maybe [Int] -> SymStateEnv -> SymStateEnv
getNodeCoorScopeEnv nodeCoor maybeEdge env = let
  loc = "SymbolicExecution.Internal.Internal.getNodeCoorScopeEnv"
  logContents = [
    ("nodeCoor",show nodeCoor),
    ("maybeEdge",show maybeEdge),
    ("env",show env)]
  scopeStart = CFGT.branchStart $ CFGT.varFrame nodeCoor
  scopeEnd   = CFGT.branchEnd $ CFGT.varFrame nodeCoor in if
  | scopeStart == 0 -> env
  | otherwise -> let
      filtering = Map.filterWithKey f env
      f = \case
        ScopeRange sr@CFGT.SR{} ->
          const $ CFGT.branchStart sr == scopeStart
        _ -> const False in if
      | Map.size filtering == 1 -> let
          [(_,symExpr)] = Map.toList filtering in
          studySymExpr symExpr
      | otherwise -> error $ constructErrorMsg loc "TODO2" $ logContents
          ++ [("filtering",show filtering)]
  where
  studySymExpr :: SymExpr -> SymStateEnv
  studySymExpr symExpr = let
    loc = "SymbolicExecution.Internal.Internal.getNodeCoorScopeEnv.studySymExpr"
    logContents = [("symExpr",show symExpr)] in case symExpr of
    SIte _ ifEnv maybeElseEnv -> case maybeEdge of
      Nothing -> error $ constructErrorMsg loc "won't happen" logContents
      Just [_] -> ifEnv
      Just [ifStart,elseStart]
        | CFGT.varDeclAt nodeCoor `elem` [ifStart .. elseStart-1] -> ifEnv
        | otherwise -> fromJust maybeElseEnv
    _ -> error $ constructErrorMsg loc "TODO" logContents
    

conjunctConditions :: [SymExpr] -> SymExpr
conjunctConditions conds = let
  loc = "SymbolicExecution.Internal.Internal.conjunctConditions"
  logContents = [("conds",show conds)] in
  case conds of
    [] -> error $ constructErrorMsg loc "won't happen" logContents
    (cond : rest) -> foldl' (\acc r -> SBin acc And r) cond rest

normalizeConditions2 :: SymExpr -> SymExpr
normalizeConditions2 cond = let
  loc = "SymbolicExecution.Internal.Internal.normalizeConditions2"
  logContents = [("cond",show cond)] in
  case cond of
    SBin expr1 And expr2 -> case (expr1,expr2) of
      (SBool True,_)  -> normalizeConditions2 expr2
      (_,SBool True)  -> normalizeConditions2 expr1
      (SBool False,_) -> expr1
      (_,SBool False) -> expr2
      _               -> SBin (normalizeConditions2 expr1) And (normalizeConditions2 expr2)
    SBin expr1 Or expr2  -> case (expr1,expr2) of
      (SBool True,_)  -> expr1
      (_,SBool True)  -> expr2
      (SBool False,_) -> normalizeConditions2 expr2
      (_,SBool False) -> normalizeConditions2 expr1
      _               -> SBin (normalizeConditions2 expr1) Or (normalizeConditions2 expr2)
    SBin expr1 op expr2
      | op `elem` [Eq,Neq] -> SBin (normalizeConditions2 expr1) op (normalizeConditions2 expr2)
      | otherwise          -> cond
    _ -> cond

-- this function removes SBool True
-- because an expression such as „y == j && True“ equals „y == j“
normalizeConditions :: [SymExpr] -> [SymExpr]
normalizeConditions conds = let
  noTrues = filter (/= SBool True) in case conds of
  [SBool True] -> conds
  _ | any (== SBool False) conds -> [SBool False]
  (SBool True : rest) -> SBool True : noTrues rest
  _ -> noTrues conds

modifyVoidMethod :: SymStateEnv -> SymStateEnv
modifyVoidMethod sy
  | Map.size sy == 1 = case Map.lookup MethodHandle sy of
      Just (SMethodHandle Void _) -> Map.insert (Return Nothing) SymReturnVoid sy
      Nothing -> error $ "TODO1: SymbolicExecution.Internal.Internal.whenVoidMethod:\n  " ++ show sy
  | Map.null sy = error $ "TODO2: SymbolicExecution.Internal.Internal.whenVoidMethod"
  | otherwise = sy

getSymExpr :: ExecutionResult -> Maybe SymExpr
getSymExpr = \case
  ER_Expr symExpr -> Just symExpr
  ER_SymStateMapEntry _ symExpr -> Just symExpr
  ER_FunCall symStateEnv -> case Map.lookup LoopFailure symStateEnv of
    Just symExpr -> Just symExpr
    Nothing -> getReturnSymExpr symStateEnv
  ER_ArrayCallExpr _ symExpr -> Just symExpr
  ER_PredefinedFunCall symExpr -> Just symExpr
  ER_VarExprObjAccess _ symExpr -> Just symExpr
  ER_Return maybeSymExpr -> maybeSymExpr
  ER_Summary _ er -> getSymExpr er
  er -> error $ "SymbolicExecution.Internal.Internal.getSymExpr ~~> TODO: " ++ show er

-- if the input is SymVar, then the return is SymVar
-- else, inner SymExprs are returned
getInnerSymVars :: SymExpr -> [SymExpr]
getInnerSymVars symExpr = let
  loc = "SymbolicExecution.Internal.getInnerSymVars" in
  case symExpr of
    SymVar _ _ _ -> [symExpr]
    SBin expr1 _ expr2 -> [expr1,expr2]
    _ -> error $ constructErrorMsg loc "TODO" [("symExpr",show symExpr)]

tellNextLog :: Log.LogTag -> SymbolicExecutionMonad String
tellNextLog logTag
  | Log.isHorizontalLine logTag =
      tell [Log.Log "?" logTag] $> "?"
  | otherwise = do
      logNum <- incrementLogEnumeration
      tell [Log.Log logNum logTag] $> logNum

tellNextNestedLog :: [Int] -> [String] -> Log.Log -> SymbolicExecutionMonad String
tellNextNestedLog baseCounter nestedLogTagStrs (Log.Log nestedCounterStr logTag) = do
  let logNum = (intercalate "." $ map show $ baseCounter) ++ "." ++ nestedCounterStr
      nestedLogTag = foldl' (\tag str ->
        Log.Nested str tag) logTag nestedLogTagStrs
  tell [Log.Log logNum nestedLogTag] $> logNum

incrementLogEnumeration :: SymbolicExecutionMonad String
incrementLogEnumeration = do
  a@(Log.Header depth counter) <- logHeader <$> get
  let logNum = intercalate "." . map show
      f = return . logNum
      --tellingIt :: (Int,String) -> (Int,String) -> SymbolicExecutionMonad ()
      --tellingIt old new = tell [Log.Log "?" $ Log.NextLogNum old new]
      --oldCounterStr = logNum counter
  if
    | depth == length counter + 1 -> do
        let newCounter = counter ++ [1]
        modify $ \symState -> SymState {
          env = env symState,
          executionResults = executionResults symState,
          logHeader = Log.Header depth newCounter
        }
        --tellingIt (depth,oldCounterStr) (depth,logNum newCounter)
        f newCounter
    | depth <= length counter -> do
        let newCounter = take (depth-1) counter ++ [(counter !! (depth-1)) + 1]
        modify $ \symState -> SymState {
          env = env symState,
          executionResults = executionResults symState,
          logHeader = Log.Header depth newCounter
        }
        --tellingIt (depth,oldCounterStr) (depth,logNum newCounter)
        f newCounter
    | otherwise -> throwError $ printf "SymbolicExecutionn.Internal.incrementLogEnumeration ==> won't happen ==> %s" (show a)

incrementLogDepth :: SymbolicExecutionMonad ()
incrementLogDepth = do
  Log.Header depth counter <- logHeader <$> get
  modify $ \symState -> SymState {
    env = env symState,
    executionResults = executionResults symState,
    logHeader = Log.Header (depth+1) counter
  }
  --tell [Log.Log "?" $ Log.IncrementLogDepth depth (depth+1)]

decrementLogDepth :: SymbolicExecutionMonad ()
decrementLogDepth = do
  Log.Header depth counter <- logHeader <$> get
  modify $ \symState -> SymState {
    env = env symState,
    executionResults = executionResults symState,
    logHeader = Log.Header (depth-1) counter
  }
  --tell [Log.Log "?" $ Log.DecrementLogDepth depth (depth-1)]
  
constructLog :: String -> String -> [(String,String)] -> SymbolicExecutionMonad String
constructLog loc tag contents = tellNextLog
  $ Log.LogTag (cyan loc) (green tag)
  $ ("  " ++)
  $ constructLogContents contents

constructLogContents :: [(String,String)] -> String
constructLogContents contents = intercalate "\n\n  "
  $ map (\(counter,(key,value)) -> printf "%s %s"
            (yellow $ printf "%d) %s:" counter key) value)
  $ zip [1::Int ..] contents

constructLogMsg :: String -> String -> [(String,String)] -> String
constructLogMsg loc tag contents = printf
  "%s in %s\n\
  \  %s"
  (green tag) (cyan loc) (constructLogContents contents)

constructErrorMsg = constructLogMsg

hasContinue :: SymStateEnv -> Bool
hasContinue = Map.member Continue

getBreaks_StateEnv :: SymStateEnv -> SymStateEnv
getBreaks_StateEnv env = let
  loc = "SymbolicExecution.Internal.Internal.getBreaks_StateEnv"
  in flip Map.filter env $ \symExpr -> case symExpr of
    SIte _ ifEnv maybe_elseEnv -> let
      if_rec = getBreaks_StateEnv ifEnv
      maybe_else_rec = getBreaks_StateEnv <$> maybe_elseEnv
      if_has_no_break = Map.null if_rec
      if_has_break = not if_has_no_break
      else_has_no_break = maybe True Map.null maybe_else_rec
      else_has_break = not else_has_no_break
      in if_has_break || else_has_break 
    SymBreak -> True
    _ -> False

getBreaks_ers :: [ExecutionResult] -> [ExecutionResult]
getBreaks_ers ers = let
  loc = "SymbolicExecution.Internal.Internal.getBreaks_ers"
  errContents er = [("er",show er),("ers",show ers)] in
  flip filter ers $ \er -> case getSummarized_er er of
    ER_SymStateMapEntry _ _ -> False
    ER_Break -> True
    ER_SymTypeInferred _ _ -> False
    ER_IfExpr _ _ (_,if_ers) (_,else_ers) -> case (getBreaks_ers if_ers,getBreaks_ers else_ers) of
      ([],[]) -> False
      _ -> True
    ER_Void -> False
    ER_Expr SymBreak -> error $ constructErrorMsg loc "TODO1" $ errContents er
    ER_Expr _ -> False
    ER_Return _ -> False
    ER_State _ -> False
    ER_Continue -> False
    ER_Entry _ _ -> False
    ER_MethodParameter _ _ -> False
    ER_FunCall _ -> False
    ER_ArrayAccess _ _ -> False
    ER_FalsifiedConditionalBranch _ _ -> False
    ER_ForAccumulatorDetected _ _ -> False
    _ -> error $ constructErrorMsg loc "TODO2" $ errContents er

getReturns_StateEnv :: SymStateEnv -> SymStateEnv
getReturns_StateEnv env = let
  loc = "SymbolicExecution.Internal.Internal.getReturns_StateEnv"
  in flip Map.filterWithKey env $ \case
    Return _ -> const True
    _ -> \case
      SIte _ ifEnv maybe_elseEnv -> let
        if_rec = getReturns_StateEnv ifEnv
        maybe_else_rec = getReturns_StateEnv <$> maybe_elseEnv
        if_has_no_return = Map.null if_rec
        if_has_return = not if_has_no_return
        else_has_no_return = maybe True Map.null maybe_else_rec
        else_has_return = not else_has_no_return
        in if_has_return || else_has_return
      _ -> False

getReturns_ers :: [ExecutionResult] -> [ExecutionResult]
getReturns_ers ers = let
  loc = "SymbolicExecution.Internal.Internal.getReturns_ers"
  errContents er = [("er",show er),("ers",show ers)] in
  flip filter ers $ \er -> case getSummarized_er er of
    ER_Return _ -> True
    ER_SymStateMapEntry _ _ -> False
    ER_SymTypeInferred _ _ -> False
    ER_Break -> False
    ER_IfExpr _ _ (_,if_ers) (_,else_ers) -> case (getReturns_ers if_ers,getReturns_ers else_ers) of
      ([],[]) -> False
      _ -> True
    ER_Void -> False
    ER_Expr _ -> False
    ER_ForLoopDone -> False
    ER_Entry _ _ -> False
    ER_MethodParameter _ _ -> False
    ER_State _ -> False
    ER_Continue -> False
    ER_FunCall _ -> False
    ER_ArrayAccess _ _ -> False
    ER_FalsifiedConditionalBranch _ _ -> False
    ER_ForAccumulatorDetected _ _ -> False
    _ -> error $ constructErrorMsg loc "TODO1" $ errContents er

-- alters the type of a global variable based on the expression and the scope it exists in
-- It is used in visitExpr ==> AssignExpr / ==> BinOpExpr
{-
 example: both z and t are global variables mentioned for the first time
    z = t;
    z = 1;
in the first expression, both z and t are of `UnknownGlobalVarSymType`
but the second expression tells me that both of them are of `UnknownNumSymType`
so when this function is used on them, for the type
 -}
inferGlobalVarType :: SymType -> ExecutionResult -> SymbolicExecutionMonad ()
inferGlobalVarType newType er = do
{-
newType: Int,
er: ER_SymStateMapEntry (VarName "y") (SymVar UnknownNumSymType "y")
 -}
  let loc = "SymbolicExecution.Internal.inferGlobalVarType"
  let logContents = [
        ("newType",show newType),
        ("er",show er)]
  tellNextLog $ Log.Affected loc ["SymType: " ++ show newType , "ExecutionResult: " ++ show er]
  case getSummarized_er er of
    ER_Summary _ innerIr -> inferGlobalVarType newType innerIr
    ER_SymStateMapEntry (VarName key) val -> do
      theEnv <- env <$> get
      logH <- logHeader <$> get
      let vns :: [String] -- vns are global variables mentioned in val
          vns = filter (flip isGlobalVariable2 theEnv) (nub $ key : getVarNames2 (VarName key,val))
      case vns of
        [] -> tellNextLog (Log.Skip loc "Nothing to infer") $> ()
        _ ->
          -- search for each occurrence of `vn` in `vns` in `theEnv`
          --     and adjust its type
          foldM_ (\ma vn -> do
            ma2 <- Map.alterF (\case
                  Nothing -> pure $ Just
                    $ SymVar newType vn []
                  Just oldSymExpr ->
                    let newType2 = pick_known_symType2
                          $ toSymType2 oldSymExpr : toSymType2 val : [newType]
                    in if newType2 == toSymType2 oldSymExpr
                         then pure $ Just oldSymExpr
                       else do
                         let newSymExpr :: SymExpr
                             newSymExpr = cast newType2 oldSymExpr
                         tellNextLog
                           $ Log.UpdateVariable (vn,show oldSymExpr,show newSymExpr) loc
                         pure $ Just newSymExpr)
                  (VarName vn) ma
            let mNewVarType = fmap toSymType2 $ Map.lookup (VarName vn) ma2
            -- the global variable vn may get mentioned in expressions other than VarName,
            -- and their types may need casting
            let ma3 = flip Map.mapWithKey ma2 $ \k v -> case (k,v) of
                  (VarName _,_) -> v
                  (_,symExpr) -> let
                    innerSymExprs = lookupPartialSymExprs vn (k,symExpr)
                    newType2 = let
                      li = maybe [] (: []) mNewVarType ++ (map toSymType2 innerSymExprs)
                      in case li of
                           [] -> error $ constructErrorMsg loc "TODO" [
                            ("symExpr",show symExpr),
                            ("innerSymExprs",show innerSymExprs)]
                           _ -> pick_known_symType2 li 
                    in cast2 vn newType2 (k,symExpr)
            let -- extract the inferred type of vn from ma3
                maybe_newConcreteType = Map.foldlWithKey' (\acc k v -> case (k,v) of
                  (VarName _,_) -> acc
                  (_,symExpr) -> case (acc,getSymType2 vn symExpr) of
                    (Nothing,x) -> x
                    (Just _,Nothing) -> acc
                    (Just type1,Just type2) -> Just $ pick_known_symType (type1,type2)
                  ) Nothing ma3
            -- modify the state accordingly
            modify $ \symState -> SymState {
              env = ma3,
              executionResults = let
                old = executionResults symState in
                case maybe_newConcreteType of
                  Nothing -> old
                  Just t -> old ++ [ER_SymTypeInferred vn t],
              logHeader = logHeader symState
            }
            return ma3
            ) theEnv vns
    _ -> tellNextLog (Log.Skip loc "Nothing to infer") $> ()

getSymType1 :: String -> SymStateEnv -> Maybe SymType
getSymType1 vn = Map.foldlWithKey' (\acc k v -> case k of
  VarName vn2
    | vn == vn2 -> pick_known_symType3 (Just $ toSymType2 v,acc)
  _ -> pick_known_symType3 (acc,getSymType2 vn v)) Nothing

pick_known_symType3 :: (Maybe SymType,Maybe SymType) -> Maybe SymType
pick_known_symType3 (one,two) = case (one,two) of
  (Nothing,Nothing) -> Nothing
  (Just t,Nothing)  -> Just t
  (Just t1,Just t2) -> Just $ pick_known_symType (t1,t2)
  (Nothing,Just t)  -> Just t

pick_known_symType4 :: [Maybe SymType] -> Maybe SymType
pick_known_symType4 = foldl' (\acc elm -> pick_known_symType3 (acc,elm)) Nothing

getSymType2 :: String -> SymExpr -> Maybe SymType
getSymType2 vn symExpr = let
  loc = "SymbolicExecution.Internal.Internal.getSymType2"
  logContents = [
    ("vn",vn),
    ("symExpr",show symExpr)] in case symExpr of
    SActions _ -> Nothing
    SMethodHandle _ _ -> Nothing
    SGlobalVars _ -> Nothing
    SVarBindings _ -> Nothing
    SVarAssignments li -> foldl'
      (\acc (vn2,(expr,_)) -> if
        | vn == vn2 -> case acc of
            Nothing -> Just $ toSymType2 expr
            Just t  -> Just $ pick_known_symType (t,toSymType2 expr)
        | otherwise -> acc
      ) Nothing li
    SFormalParms _ -> Nothing
    SLoopConditions li -> foldl' (\acc ma -> let
      study = Map.foldlWithKey' (\acc k v -> if
        | k == vn -> pick_known_symType3 (acc,Just $ toSymType2 v)
        | otherwise -> acc) Nothing ma
      in pick_known_symType3 (study,acc)) Nothing li
    SymVar t vn2 _
      | vn == vn2 -> Just t
      | otherwise -> Nothing
    SymNum _ -> Nothing
    SymInt _ -> Nothing
    SymDouble _ -> Nothing
    SymFloat _ -> Nothing
    SBool _ -> Nothing
    SymString _ -> Nothing
    SObjAcc _ -> Nothing
    SymArrayAccess li -> let
      f :: ArrayAccessionInfo -> Maybe SymType
      f = \case
        ReAssignment (either_info1,either_info2) -> pick_known_symType3 $ (,)
          (either (Just . toSymType2) f either_info1)
          (either (Just . toSymType2) f either_info2)
        ViaConstantIndex (t,_,_) -> Just t
        ViaNonConstantIndex (t,_,_) -> Just t
        AccessionViaObject expr -> case expr of
          SObjAcc [_,"length"] -> Just Int
          _ -> error $ constructErrorMsg loc "TODO" $ logContents ++ [("expr",show expr)]
      in foldl' (\acc (_,info) -> pick_known_symType3 (acc,f info)) Nothing li
    SBin expr1 op expr2 -> let
      tu = (getSymType2 vn expr1,getSymType2 vn expr2) in if
      | op `elem` [Eq,Neq,Lt,Le,Gt,Ge,And,Or] -> case tu of
          (Nothing,Nothing) -> Nothing
          _ -> Just Bool
      | op `elem` [Add,Sub,Mul,Div,Mod] -> case tu of
          (Nothing,Nothing) -> Nothing
          (Just t1,Nothing) -> Just $ pick_known_symType (t1,UnknownNumSymType)
          (Nothing,Just t2) -> Just $ pick_known_symType (UnknownNumSymType,t2)
          (Just t1,Just t2) -> Just $ pick_known_symType2 [t1,t2,UnknownNumSymType]
    SNot expr -> fmap (const Bool) $ getSymType2 vn expr
    SymNull _ -> Nothing
    SymUnknown (vn2,expr) _
      | vn == vn2 -> Just $ toSymType2 expr
      | otherwise -> Nothing
    --SIte SymExpr SymStateEnv (Maybe SymStateEnv)
    SIte ifCond ifState maybeElseState -> let
      one   = getSymType2 vn ifCond
      two   = getSymType1 vn ifState
      three = case getSymType1 vn <$> maybeElseState of
        Just x -> x
        Nothing -> Nothing
      in pick_known_symType4 [one,two,three]
    SLoop _ _ _ _ _ -> Nothing
    SymReturnVoid -> Nothing
    SArrayIndexAccess t vn2 _
      | vn == vn2 -> Just t
      | otherwise -> Nothing
    _ -> error $ constructErrorMsg loc "TODO2" logContents where

-- get the SymType of the array mentioned in the condition
-- So far this is being used only in `JML.Internal.LoopInvariants.inferSearchExclusionTemplates`
get_StateChangingCondition_arraySymType :: [(SymType, String, [(CFGT.Node_Coor,String)])] -> StateChangingCondition -> SymType
get_StateChangingCondition_arraySymType dynamicallyAccessedArrays cond = let
  loc = "SymbolicExecution.Internal.Internal.get_StateChangingCondition_arraySymType"
  logContents = [
    ("dynamicallyAccessedArrays",show dynamicallyAccessedArrays),
    ("cond",show cond)] in
  case cond of
    -- you get array type from LoopSummary: `dynamicallyAccessedArrays`
    ElemInArray arrName _ _ -> let
      finding = flip find dynamicallyAccessedArrays
        $ \(_,arrName2,_) -> arrName == arrName2 in
      case finding of
        Just (arrType,_,_) -> arrType
        _ -> error $ constructErrorMsg loc "TODO1" logContents
    _ -> error $ constructErrorMsg loc "TODO2" $ logContents
           ++ [("logContents",show logContents)
               ,("cond",show cond)]

getSummarized_er :: ExecutionResult -> ExecutionResult
getSummarized_er = \case
  ER_Summary _ er -> getSummarized_er er
  er -> er

------------------------------
------------------------------
------------------------------

getVarName :: SymExpr -> String
getVarName symExpr = let
  loc = "SymbolicExecution.Internal.Internal.getVarName" in
  case symExpr of
    SymVar _ varName _ -> varName
    SArrayIndexAccess _ vn _ -> vn
    SBin expr1 _ expr2 ->
      let n1 = if isVar expr1 then Just $ getVarName expr1 else Nothing
          n2 = if isVar expr2 then Just $ getVarName expr2 else Nothing
      in case (n1,n2) of
           (Nothing,Nothing) -> error
             $ constructErrorMsg loc "won't happen1" [("symExpr",show symExpr)]
           (Just n,Nothing) -> n
           (Nothing,Just n) -> n
           (Just x,Just y) -> error
             $ constructErrorMsg loc "TODO1" [("symExpr",show symExpr)]
    SObjAcc [arrName,"length"] -> arrName
    _ -> error $ constructErrorMsg loc "TODO2" [("symExpr",show symExpr)]

getAccessedArraysNamesViaNamedIndexes :: [String] -> SymExpr -> [(SymType,String)]
getAccessedArraysNamesViaNamedIndexes indexes symExpr = let
  loc = "SymbolicExecution.Internal.Internal.getAccessedArraysNamesViaNamedIndexes"
  logContents = [("indexes",show indexes),("symExpr",show symExpr)]
  in case symExpr of
    SymVar _ _ _ -> []
    SArrayIndexAccess arrType arrName (indexVars,indexSymExpr)
      | any (`elem` indexes) indexVars -> [(arrType,arrName)]
      | otherwise -> case indexSymExpr of
          SymVar _ index _
            | index `elem` indexes -> [(arrType,arrName)]
            | otherwise -> []
    SBin expr1 _ expr2 -> concatMap (getAccessedArraysNamesViaNamedIndexes indexes) [expr1,expr2]
    SymString _ -> []
    SymNum    _ -> []
    SymInt    _ -> []
    SymDouble _ -> []
    SymFloat  _ -> []
    SBool     _ -> []
    _ -> error $ constructErrorMsg loc "TODO" logContents

get_SItes :: SymStateEnv -> SymStateEnv
get_SItes m = flip Map.filterWithKey m $ \_ -> \case
  SIte _ _ _ -> True
  _ -> False

get_scopeRanges :: SymStateEnv -> SymStateEnv
get_scopeRanges m = flip Map.filterWithKey m $ \case
  ScopeRange _ -> const True
  _ -> const False

get_SLoops :: SymStateEnv -> SymStateEnv
get_SLoops m = flip Map.filterWithKey m $ \_ -> \case
  SLoop _ _ _ _ _ -> True
  _ -> False
  
findVarName :: String -> SymStateEnv -> Maybe SymExpr
findVarName str = Map.lookup (VarName str)

findVarName_via_coor :: (String,CFGT.ScopeRange) -> SymStateEnv -> Maybe SymExpr
findVarName_via_coor (varName,br) s = do
  symExpr <- Map.lookup (ScopeRange br) s
  case symExpr of
    SIte _ ifBranchSymStateEnv mElseBranchSymStateEnv ->
      let mSearch1 = Map.lookup (VarName varName) ifBranchSymStateEnv
          mSearch2 = mElseBranchSymStateEnv >>= Map.lookup (VarName varName)
      in mSearch1 <|> mSearch2
    tu -> error $ "TODO: findVarName_via_coor ==> " ++ show tu
{-
simplify :: SymExpr -> SymExpr
simplify = \case
  SymFormalParam _ _ (Just expr) -> expr
  SymGlobalVar _ _ (Just expr) -> expr
  e -> e
-}

multiplyOps :: SymBinOp -> SymBinOp -> SymBinOp
multiplyOps op1 op2 = case (op1,op2) of
  (Add,Add) -> Add
  (Add,Sub) -> Sub
  (Sub,Add) -> Sub
  (Sub,Sub) -> Add
  _ -> error "won't happen"

-- `newSymNum` is used to create either SymNum 1 or SymNum -1
-- This comes in handy while using multiplOps in Calculator.hs
newSymNum :: SymBinOp -> SymExpr
newSymNum = \case
  Add -> SymNum 1
  Sub -> SymNum (-1)
  _   -> error "won't happen"

isTypeNumeric :: SymType -> Bool
isTypeNumeric = \case
  Int -> True
  Double -> True
  Float -> True
  UnknownNumSymType -> True
  _ -> False

-- The type of the variable in `symExpr` needs to conform to `symType`.
-- This matters in the context of `AssignExpr`, and `BinOpExpr`
cast :: SymType -> SymExpr -> SymExpr
cast symType symExpr = case (symType,symExpr) of
  ----------
  (_,SymVar t vn maybe_var_info)
    | symType `isInstanceOf` t ->
        SymVar symType vn maybe_var_info
  ----------
  (String, SymString _) -> symExpr
  (String, SymFun ToString _) -> symExpr
  (String, _)
    | not (symType `isInstanceOf` toSymType2 symExpr) ->
        SymFun ToString symExpr
  ----------
  -- when type is Bool, types of expr1 and expr2 may not necessarily be Bool
  -- Example: (Bool , SBin (SObjAcc ["arr","length"]) Le (SymInt 1))
  (Bool,SBin expr1 op expr2) ->
    let newType = pick_known_symType (toSymType2 expr1,toSymType2 expr2)
    in SBin (cast newType expr1) op (cast newType expr2)
  ----------
  (_,SBin expr1 op expr2) -> SBin (cast symType expr1) op (cast symType expr2)
  ----------
  (Int,SymInt num) -> SymInt num
  (UnknownNumSymType,SymInt _) -> symExpr
  (UnknownGlobalVarSymType,SymInt _) -> symExpr
  ----------
  (_,SymNull t)
    | symType `isInstanceOf` t -> SymNull symType
  ----------
  (Int,SymNum num) -> SymInt (round num)
  (Double,SymNum num) -> SymDouble (toDouble num)
  (Float,SymNum num) -> SymFloat num
  (UnknownNumSymType, SymNum _) -> symExpr
  (UnknownGlobalVarSymType,SymNum _) -> symExpr
  ----------
  (UnknownNumSymType,SymVar UnknownGlobalVarSymType vn maybe_var_info) ->
    SymVar UnknownNumSymType vn maybe_var_info
  ----------
  (UnknownGlobalVarSymType,SymString _) -> symExpr
  ----------
  (_,SymUnknown (vn,expr) reasons) ->
    let t3 = toSymType2 expr
    in if symType `isInstanceOf` t3
         then let newType = pick_known_symType2 [symType,t3]
              in SymUnknown (vn,cast newType expr) reasons
       else error
         $ printf "TODO1 ~~> cast (%s) (%s)" (show symType) (show symExpr)
  ----------
  --SymArray (Maybe SymType) (Maybe Int) [SymExpr]
  (Array t,SymArray mt2 mInt symExprs)
    | any (t `isInstanceOf`)
          (maybe [] ((: []) . id) mt2 ++ map toSymType2 symExprs) ->
        SymArray (Just t) mInt
          $ map (cast t) symExprs
    | otherwise -> error
        $ printf "TODO2 ~~> cast (%s) (%s)" (show symType) (show symExpr)
  ----------
  (t1,SymFun pf expr) ->
    SymFun pf $ cast t1 expr
  ----------
  (_,SObjAcc _) -> symExpr
  ----------
  _
    | toSymType2 symExpr `isInstanceOf` symType -> symExpr
    | symType `isInstanceOf` toSymType2 symExpr -> error
        $ printf "TODO3 ~~> make type %s ~~> cast (%s) (%s)" (show symType) (show symType) (show symExpr)
    | otherwise -> symExpr
 -- | otherwise -> error $ printf "TODO4 ~~> cast (%s) (%s)" (show symType) (show symExpr)

-- this function checks the relatability of two SymTypes to each other
-- Int and String are not related (therefore you can't cast one to the other)
-- `UnknownNumSymType` is related to Int, Double, etc..., but not to String
-- `UnknownGlobalVarSymType` is related to all types
isInstanceOf :: SymType -> SymType -> Bool
isInstanceOf UnknownGlobalVarSymType UnknownGlobalVarSymType = True
isInstanceOf UnknownGlobalVarSymType _ = False
isInstanceOf _ UnknownGlobalVarSymType = True
----------
isInstanceOf UnknownNumSymType UnknownNumSymType = True
isInstanceOf UnknownNumSymType _ = False
isInstanceOf t1 UnknownNumSymType = isTypeNumeric t1
----------
isInstanceOf t1 t2 = t1 == t2

-- the difference between `cast` and `cast2`
--     is that `cast` adjusts the type of the SymExpr,
--     while `cast2` adjusts SymExpr partially

-- `vn` is searched in `symExpr`,
--     and only that parts in `symExpr` which contain `vn`
--     are being casted

-- SBin is treated as atomic,
--     which means this functions is only relevant for SIte, SFor, etc
cast2 :: String -> SymType -> (SymStateKey,SymExpr) -> SymExpr
cast2 vn newType tu@(symStateKey,symExpr) = case symStateKey of
  VarName vn0
    | vn == vn0 -> cast newType symExpr
  _ -> case symExpr of
         SIte ifCond ifSymStateEnv maybeElseSymStateEnv ->
           let ifCond2 :: SymExpr
               ifCond2 = cast2 vn newType (symStateKey,ifCond)
               ifSymStateEnv2 :: SymStateEnv
               ifSymStateEnv2 = Map.map
                 (cast2 vn newType . (,) symStateKey) ifSymStateEnv
               maybeElseSymStateEnv2 :: Maybe SymStateEnv
               maybeElseSymStateEnv2 = flip fmap maybeElseSymStateEnv $ \elseSymStateEnv ->
                 Map.map (cast2 vn newType . (,) symStateKey) elseSymStateEnv
           in SIte ifCond2 ifSymStateEnv2 maybeElseSymStateEnv2
         SymVar _ vn2 _
           | vn == vn2 -> cast newType symExpr
           | otherwise -> symExpr
         SGlobalVars _ -> symExpr
         SMethodHandle _ _ -> symExpr
         SFormalParms _ -> symExpr
         SBin _ op _
           | vn `existsInWithKey` tu -> cast newType symExpr
           | otherwise -> symExpr
         SVarAssignments li -> SVarAssignments $ flip map li $ \(vn2,(expr,coor)) ->
           (vn2,(cast2 vn newType (VarName vn2,expr),coor))
         SymUnknown (vn,expr) reasons -> SymUnknown (vn,cast2 vn newType (symStateKey,expr)) reasons 
         SVarBindings _ -> symExpr
         SActions _ -> symExpr
         SymNum _ -> symExpr
         SymInt _ -> symExpr
         SymDouble _ -> symExpr
         SBool _ -> symExpr
         SymString _ -> symExpr
         SymArray mt ms li -> SymArray mt ms $ map (cast2 vn newType . (,) symStateKey) li
         SymNull _ -> symExpr
         SArrayIndexAccess _ _ _ -> symExpr
         SObjAcc _ -> symExpr
         SLoopConditions li -> SLoopConditions
           $ flip map li $ Map.mapWithKey $ \k v -> if
             | k==vn     -> cast newType v
             | otherwise -> v
         SLoop _ _ _ _ _ -> symExpr
         SymReturnVoid -> symExpr
         SymArrayAccess _ -> symExpr
         _ -> error $ printf
           "SymbolicExecution.Internal.cast2 ==> TODO ==>\n\n\
           \1) %s\n\n\
           \2) %s\n\n\
           \3) %s" vn (show newType) (show tu)

-- A non-atomic SymExpr contains a plural number of SymExprs.
-- This function returns all inner SymExprs inside that non-atomic SymExpr
--     which contain that VarName `vn`
-- So far, this function is relevant in finding out the types of SymExprs
--     that is why in SymUnknown, the SymExpr gets mutated (SymUnknown is not returned)
lookupPartialSymExprs :: String -> (SymStateKey,SymExpr) -> [SymExpr]
lookupPartialSymExprs vn tu@(symStateKey,symExpr) = case symStateKey of
  VarName vn0
    | vn0 == vn -> [symExpr]
  _ -> case symExpr of
      ----------
      SIte ifCond ifSymStateEnv maybeElseSymStateEnv ->
        lookupPartialSymExprs vn (symStateKey,ifCond) ++
        foldl' (\l -> lookupPartialSymExprs vn . (,) symStateKey) [] ifSymStateEnv ++
        case maybeElseSymStateEnv of
          Just elseSymStateEnv -> foldl' (\l -> lookupPartialSymExprs vn . (,) symStateKey) [] elseSymStateEnv
          Nothing -> []
      ----------
      SymVar _ vn2 _
        | vn == vn2 -> [symExpr]
        | otherwise -> []
      ----------
      SGlobalVars _ -> []
      ----------
      SActions symExprs -> concatMap (lookupPartialSymExprs vn . (,) symStateKey) symExprs
      ----------
      SMethodHandle _ _ -> []
      ----------
      SFormalParms _ -> []
      ----------
      SVarBindings _ -> []
      ----------
      SBin symExpr1 _ symExpr2 ->
        let one = concatMap (lookupPartialSymExprs vn . (,) symStateKey) [symExpr1,symExpr2]
        in if null one
             then []
           else one ++ [symExpr] -- because SBin is somehow atomic even though it is not :/
      ----------
      SVarAssignments li -> flip concatMap li $ \(vn2,(symExpr,_)) ->
        lookupPartialSymExprs vn (VarName vn2,symExpr)
      ----------
      SymUnknown (_,ex) _ -> lookupPartialSymExprs vn (symStateKey,ex)
      ----------
      SymNum _ -> []
      ----------
      SymInt _ -> []
      ----------
      SymDouble _ -> []
      ----------
      SymString _ -> []
      ----------
      SObjAcc _ -> []
      ----------
      SBool _ -> []
      ----------
      SymFun pf innerSymExpr ->
        let x = lookupPartialSymExprs vn (symStateKey,innerSymExpr)
        in if null x
             then []
           else x ++ [symExpr]
      ----------
      SLoopConditions li -> flip concatMap li
        $ Map.foldMapWithKey $ \k v -> if
          | k==vn     -> [v]
          | otherwise -> []
      ----------
    --(temp ,, (VarName "arr",SymArray (Just Int) (Just 9) [SymInt 5,SymInt 4,SymInt 6,SymInt 4,SymInt 7,SymInt 8,SymInt 9,SymInt 0,SymInt 1]))
    --SymArray (Just Int) (Just 9) [SymInt 5,SymInt 4,SymInt 6,SymInt 4,SymInt 7,SymInt 8,SymInt 9,SymInt 0,SymInt 1]
      SymArray _ _ elems -> flip concatMap elems
        $ lookupPartialSymExprs vn . (,) symStateKey
      ----------
    --(ScopeRange (SR {branchStart = 6, branchEnd = 2}),
    -- SArrayIndexAccess (Array Int) "arr" (SymVar UnknownGlobalVarSymType "i"))
      SArrayIndexAccess _ arrName (_,indexSymExpr) -> let
        x = lookupPartialSymExprs vn (symStateKey,indexSymExpr) in if
        | arrName == vn -> [symExpr] ++ x
        | otherwise -> x
      ----------
      SymContinue -> []
      SymBreak -> []
      SException _ _ _ -> []
      SymArrayAccess _ -> []
      _ -> error
        $ printf "SymbolicExecution.Internal.lookupPartialSymExprs ==> TODO ==> (%s ,, %s)" vn (show tu)

-- it tells whether a VarName exists in a SymExpr
-- This function was originally written to test `inferGlobalVarType`
-- it's also being used in `Math.Isolator.isolate`
existsInWithKey :: String -> (SymStateKey,SymExpr) -> Bool
existsInWithKey vn tu@(symStateKey,symExpr) = (case symStateKey of
  VarName vn0 -> vn0 == vn
  _ -> False) || existsIn vn symExpr

-- is being used
--   1) in `existsInWithKey`
--   2) and in `getLoopCountersBounds` in the module `SymbolicExecution.Internal.LoopSummary`
--      to check the existence of the loop counter in an expression.
existsIn :: String -> SymExpr -> Bool
existsIn vn symExpr = case symExpr of
  SIte ifCond ifSymStateEnv maybeElseSymStateEnv ->
    vn `existsIn` ifCond
    || any (vn `existsIn`) ifSymStateEnv
    || case (fmap (any (vn `existsIn`)) maybeElseSymStateEnv) of
         Nothing -> False
         Just False -> False
         Just True -> True
  SymVar _ vn2 _ -> vn == vn2
  SymNum _ -> False
  SymInt _ -> False
  SymString _ -> False
  SGlobalVars _ -> False
  SMethodHandle _ _ -> False
  SFormalParms _ -> False
  SBin symExpr1 _ symExpr2 -> any (vn `existsIn`) [symExpr1,symExpr2]
  SVarAssignments _ -> False
  SymUnknown (_,expr) _ -> existsIn vn expr
  SymFun _ expr -> existsIn vn expr
  --SArrayIndexAccess (SYT.Array SYT.Int) "a" (SYT.SymVar SYT.Int "i" [])
  SArrayIndexAccess _ vn2 _ -> vn == vn2
  SObjAcc _ -> False
  SymNull _ -> False
  SNot expr -> vn `existsIn` expr
  SBool _ -> False
  _ -> error
    $ printf "SymbolicExecution.Internal.existsIn ==> TODO ==> (%s ,, %s)" vn (show symExpr)

isUnknownGlobalVarSymType :: SymType -> Bool
isUnknownGlobalVarSymType = \case
  UnknownGlobalVarSymType -> True
  _ -> False

isUnknownNumSymType :: SymType -> Bool
isUnknownNumSymType = \case
  UnknownNumSymType -> True
  _ -> False

toDouble :: Float -> Double
toDouble = read . show

getIntegralArithBinOp :: Integral a => SymBinOp -> (a -> a -> a)
getIntegralArithBinOp = \case
    Add -> (+)
    Mul -> (*)
    Sub -> (-)
    Mod -> mod

getFractionalArithBinOp :: Fractional a => SymBinOp -> (a -> a -> a)
getFractionalArithBinOp = \case
    Add -> (+)
    Mul -> (*)
    Sub -> (-)
    Div -> (/)

getArithBoolOp :: Ord a => SymBinOp -> (a -> a -> Bool)
getArithBoolOp = \case
  Eq -> (==)
  Neq -> (/=)
  Lt -> (<)
  Le -> (<=)
  Gt -> (>)
  Ge -> (>=)
  op -> error $ "getArithBoolOp:: " ++ show op

getBoolOp :: SymBinOp -> (Bool -> Bool -> Bool)
getBoolOp = \case
  And -> (&&)
  Or -> (||)

toBinSymExpr :: SymBinOp -> (SymExpr, SymExpr) -> SymExpr
toBinSymExpr op (expr1,expr2) = SBin expr1 op expr2

negate :: SymExpr -> SymExpr
negate symExpr = case symExpr of
  SBool True  -> SBool False
  SBool False -> SBool True
--SArrayIndexAccess (Array Int) "arr" (SymInt 0)
  SArrayIndexAccess (Array t) _ _ ->
    SBin (cast t $ SymNum (-1)) Mul symExpr
  SymUnknown (x,expr) reasons -> SymUnknown (x,negate expr) reasons
  SymVar t _ _ -> let
    minusOne = cast t $ SymNum 1
    in SBin minusOne Mul symExpr
  SymPreScope _ (t,_) -> let
    minusOne = cast t $ SymNum 1
    in SBin minusOne Mul symExpr
--SBin (SymVar Int "i") Lt (SymVar Int "n")
  SBin expr1 op expr2
    | isBooleanOperator op -> case op of
        Eq  -> SBin expr1 Neq expr2
        Neq -> SBin expr1 Eq  expr2
        Lt  -> SBin expr1 Ge expr2
        Le  -> SBin expr1 Gt expr2
        Gt  -> SBin expr1 Le expr2
        Ge  -> SBin expr1 Lt expr2
        And -> SBin (negate expr1) Or  (negate expr2)
        Or  -> SBin (negate expr1) And (negate expr2)
    | isArithmeticOperator op -> let
        theType = toSymType2 symExpr
        in SBin (cast theType $ SymNum (-1)) Mul symExpr
  _ -> error $ "TODO: SymbolicExecution.Internal.Internal.negate ~~> " ++ show symExpr

negateOp :: SymBinOp -> SymBinOp
negateOp = \case
  Add -> Sub
  Sub -> Add
  _   -> error "negateOP ==> won't happen"

------------------------------
------------------------------
------------------------------

getVarBindings :: SymStateEnv -> Map.Map String CFGT.Node_Coor
getVarBindings symStateEnv = case Map.lookup VarBindings symStateEnv of
  Nothing -> Map.empty
  Just (SVarBindings li) -> li

getNewVarBinding :: CFGT.Node_Coor -> AST.Statement -> Maybe (String,CFGT.Node_Coor)
getNewVarBinding nodeCoor = \case
  -- AssignStmt {varModifier :: [Modifier], assign :: Expression}
  AST.AssignStmt _ expr -> case expr of
    --AssignExpr {assEleft :: Expression, assEright :: Expression}
    AST.AssignExpr left _ -> case left of
      AST.VarExpr{} -> case AST.varType left of
        Just _ ->
          Just (AST.varName left,
                nodeCoor)
        Nothing -> Nothing
      AST.ArrayCallExpr{} -> Nothing
      _ -> error $ "getNewVarBinding -> won't happen1: " ++ show left
    _ -> error "getNewVarBinding -> won't happen2"
  ----------
  --VarStmt {var = VarExpr {varType = Just (BuiltInType Int), varObj = [], varName = "y"}}
  stmt@AST.VarStmt{} -> case AST.var stmt of
    AST.VarExpr varType _ varName -> case varType of
      Just _ -> Just (varName,nodeCoor)
      Nothing -> Nothing
    _ -> error "getNewVarBinding -> won't happen3"
  ----------
  _ -> Nothing

-- `allVarNames` are all VarNames. I search that one specific SymExpr from it using `itsSymExpr`
getNewVarAssignment :: (SymStateEnv,CFGT.Node_Coor) -> AST.Statement -> Maybe (String,(SymExpr,CFGT.Node_Coor))
getNewVarAssignment (allVarNames,nodeCoor) = \case
  -- AssignStmt {varModifier :: [Modifier], assign :: Expression}
  AST.AssignStmt _ expr -> case expr of
    --AssignExpr {assEleft :: Expression, assEright :: Expression}
    AST.AssignExpr left _ -> case left of
      AST.VarExpr{} ->
        let vn = AST.varName left
        in Just (vn,(itsSymExpr vn,nodeCoor))
      AST.ArrayCallExpr{} ->
        let vn = AST.getVarName left
        in Just (vn,(itsSymExpr vn,nodeCoor))
      _ -> error $ "TODO :: getNewVarAssignment: " ++ show left
    _ -> error "getNewVarAssignment -> won't happen1"
  ----------
  stmt@AST.VarStmt{} -> Nothing{-case AST.var stmt of
    AST.VarExpr varType _ varName -> case varType of
      Just _ -> Just (varName,nodeCoor)
      Nothing -> Nothing
    _ -> error "getNewVarAssignment -> won't happen3"-}
  ----------
  stmt@AST.FunCallStmt{} -> Nothing
  ----------
  AST.ContinueStmt -> Nothing
  ----------
  AST.BreakStmt -> Nothing
  ----------
  stmt -> error $ printf "getNewVarAssignment ==> TODO: (%s,%s)" (show nodeCoor) (show stmt)
  where
  itsSymExpr :: String -> SymExpr
  itsSymExpr vn = case Map.lookup (VarName vn) allVarNames of
    Nothing -> error $ printf "SymbolicExecution.Internal.getNewVarAssignment ==> won't happen:\n%s\n%s" vn (show allVarNames)
    Just symExpr -> symExpr

getVarNames :: SymStateEnv -> SymStateEnv
getVarNames symStateEnv = flip Map.filterWithKey symStateEnv $ \k _ -> case k of
  VarName _ -> True
  _ -> False

getVarNames2 :: (SymStateKey,SymExpr) -> [String]
getVarNames2 (symStateKey,symExpr) = (case symStateKey of
  VarName vn -> [vn]
  _ -> []) ++ case symExpr of
    SymVar _ varName _ -> [varName]
    SBin symExpr1 _ symExpr2 ->
      getVarNames2 (symStateKey,symExpr1) ++ getVarNames2 (symStateKey,symExpr2)
    SNot symExpr -> getVarNames2 (symStateKey,symExpr)
    SArrayIndexAccess s1 s2 _ -> [s2]
    SymArray onw two three -> []
    SymUnknown _ _ -> []
    SymNull _ -> []
    SymDouble _ -> []
    SymInt _ -> []
    SymString _ -> []
    SymNum _ -> []
    SException _ _ _ -> []
    SObjAcc [arrName,"length"] -> []
    SymFun _ expr -> getVarNames2 (symStateKey,expr)
    SBool _ -> []
    symExpr -> error $ "TODO3:: getVarNames2 ==> " ++ show symExpr

getVarNames3 :: SymExpr -> [String]
getVarNames3 symExpr = let
  loc = "SymbolicExecution.Internal.Internal.getVarNames3" in
  case symExpr of
    SymVar _ varName _ -> [varName]
    SBin symExpr1 _ symExpr2 ->
      getVarNames3 symExpr1 ++ getVarNames3 symExpr2
    SNot symExpr -> getVarNames3 symExpr
    SArrayIndexAccess _ s2 (_,s3) -> [s2] ++ getVarNames3 s3
    SymArray onw two three -> []
    SymUnknown (vn,symExpr2) _
      | null vn -> error $ constructErrorMsg loc "TODO" [("symExpr",show symExpr)]
      | otherwise -> [vn]
    SymNull _ -> []
    SymDouble _ -> []
    SymInt _ -> []
    SymString _ -> []
    SymNum _ -> []
    SException _ _ _ -> []
    SObjAcc [arrName,"length"] -> []
    SymFun _ expr -> getVarNames3 expr
    SBool _ -> []
    symExpr -> error $ "TODO:: SymbolicExecution.Internal.getVarNames3 ==> " ++ show symExpr

-- `getVarNames4` is to be used exclusively on if, for, and other kinds of `SymExpr`s
-- which cause new branching
-- it traverses the inner SymStates, and returns their VarNames
getVarNames4 :: SymExpr -> [SymStateEnv]
getVarNames4 = \case
  SIte _ ifSymStateEnv mElseSymStateEnv ->
    getVarNames ifSymStateEnv : case mElseSymStateEnv of
      Nothing -> []
      Just elseSymStateEnv -> [getVarNames elseSymStateEnv]
  symExpr -> error $ "TODO: SymbolicExecution.Internal.getVarNames4" ++ show symExpr

getVarNameSymType :: String -> SymStateEnv -> Maybe SymType
getVarNameSymType varName ma = fmap toSymType2 (Map.lookup (VarName varName) ma)

getVarNameSymExpr :: String -> SymStateEnv -> Maybe SymExpr
getVarNameSymExpr varName ma = fmap id (Map.lookup (VarName varName) ma)

getScopeRanges :: SymStateEnv -> SymStateEnv
getScopeRanges = Map.filterWithKey $ \case
  ScopeRange _ -> const True
  _ -> const False

getActions :: SymStateEnv -> [SymExpr]
getActions = maybe [] (\(SActions li) -> li) . Map.lookup Actions

getVarAssignments :: SymStateEnv -> [(String,(SymExpr,CFGT.Node_Coor))]
getVarAssignments = maybe [] (\(SVarAssignments li) -> li) . Map.lookup VarAssignments

get_ER_IfExprs :: [ExecutionResult] -> [ExecutionResult]
get_ER_IfExprs ers = catMaybes [res
  | er <- ers
  , let res = case getSummarized_er er of
          ER_IfExpr _ _ _ _ -> Just er
          _ -> Nothing
  ]

isReassigned :: String -> SymStateEnv -> Bool
isReassigned vn sy = case find (\(vn2,_) -> vn2 == vn) (getVarAssignments sy) of
  Just _ -> True
  Nothing -> False

isNotAssigned :: String -> SymExpr -> Bool
isNotAssigned vn symExpr = case symExpr of
  SymVar _ vn2 _ -> vn == vn2
  _ -> False

getGlobalVars :: SymStateEnv -> [String]
getGlobalVars = maybe [] (\(SGlobalVars li) -> li) . Map.lookup GlobalVars

getGlobalVars2 :: SymStateEnv -> SymStateEnv
getGlobalVars2 ma =
  let --isGlobalVariable2 :: String -> SymStateEnv -> Bool
      --isGlobalVariable3 :: (Maybe SymExpr,Maybe SymExpr,Maybe SymExpr) -> String -> Bool
      tu@(globals,formals,locals) = (Map.lookup GlobalVars ma,Map.lookup FormalParms ma,Map.lookup VarBindings ma)
  in flip Map.filterWithKey ma $ \k _ -> case k of
       VarName vn -> isGlobalVariable3 tu vn
       _ -> False

getFormalParms :: SymStateEnv -> [String]
getFormalParms = maybe [] (\(SFormalParms li) -> li) . Map.lookup FormalParms

getFormalParms2 :: SymStateEnv -> SymStateEnv
getFormalParms2 ma =
  let formalPs = getFormalParms ma
  in flip Map.filterWithKey ma $ \k _ -> case k of
       VarName vn -> vn `elem` formalPs
       _ -> False

-- `getScopedGlobalVarsSymExpr` returns all the SymExprs
--     which are related to all Global variables
--     which occur in a specific scope

-- The scope is passed via an SymExpr, such as `SIte SymExpr SymState (Maybe SymState)`

{-
Example: Observe the following example:
public int ifFun4(int n) {
  if(y>=0) {
    y += n;
  }
  return y;
}

symExpr =
    SIte (SBin (SymVar UnknownNumSymType "y") Ge (SymNum 0.0))
    (SymState {env = fromList [
        (MethodHandle,SMethodHandle (Int,"ifFun4")),
        (GlobalVars,SGlobalVars ["y"]),
        (FormalParms,SFormalParms ["n"]),
        (VarAssignments,SVarAssignments [("y",Node_Coor {varDeclAt = 2, varFrame = SR {branchStart = 1, branchEnd = 3}})]),
        (VarName "n",SymVar Int "n"),
        (VarName "y",SBin (SymVar Int "y") Add (SymVar Int "n"))
    ], pc = []})
    Nothing

getScopedGlobalVarsSymExpr symExpr =
    [
     ("y",[SymVar UnknownNumSymType "y",
           SBin (SymVar UnknownNumSymType "y") Ge (SymNum 0.0),
           SymVar Int "y",
           SBin (SymVar Int "y") Add (SymVar Int "n"),
           SBin (SymVar Int "y") Add (SymVar Int "n")])
    ]
-}
getScopedGlobalVarsSymExprs :: (SymStateKey,SymExpr) -> SymbolicExecutionMonad [(String,[SymExpr])]
getScopedGlobalVarsSymExprs (symStateKey,symExpr) = do
  theEnv <- env <$> get
  let global_vns = getGlobalVars theEnv
      -- `varNames_with_exprs1` gives me all the SymExprs
      -- which were mentioned in the ifSymState and elseSymState
      -- VarNames are excluded. `varNames_with_exprs2` gives me the VarNames
      varNames_with_exprs1 :: [(String,[SymExpr])]
      varNames_with_exprs1 = flip map global_vns $ \vn ->
        (vn,lookupPartialSymExprs vn (symStateKey,symExpr))
      varNames_with_exprs2 :: [(String,SymExpr)]
      varNames_with_exprs2 = flip concatMap (getVarNames4 symExpr)
        $ (map (\(VarName vn,e) -> (vn,e))
           . Map.toList
           . Map.filterWithKey (\(VarName vn) _ -> vn `elem` global_vns))
      -- `varNameInfo` returns all its info mentioned in `varNames_with_exprs1` and `varNames_with_exprs1`
      varNameSymExprs :: [(String,[SymExpr])]
      varNameSymExprs = flip map global_vns $ \vn -> (,) vn
        $ concat [symExprs | (vn2,symExprs) <- varNames_with_exprs1, vn2 == vn] ++
          [expr | (vn2,expr) <- varNames_with_exprs2, vn2 == vn]
  return varNameSymExprs

------------------------------
------------------------------
------------------------------

runMonad :: SymbolicExecutionMonad a -> (String,Either String a)
runMonad runner = let
  initialSymState = SymState
    { env = Map.empty
    , executionResults = []
    , logHeader = Log.Header
        { Log.logScopeDepth = 1
        , Log.logCounter = []
        }
    }

--run_e :: ReaderT (Config,[CFGT.CFG]) (WriterT [Log.Log] (State SymState)) (Either String a)
  run_e = runExceptT runner

--run_r :: WriterT [Log.Log] (State SymState) (Either String a)
  run_r = runReaderT run_e (defaultConfig,[])

--run_w :: State SymState ((Either String a),[Log.Log])
  run_w = runWriterT run_r

--run_s :: ((Either String a,[Log.Log]),SymState)
  run_s@((er,logs),s) = runState run_w initialSymState

  in (,) (Log.PP.ppLogs Log.PP.Console logs) er

------------------------------
------------------------------
------------------------------

{- type SymReason = ([(ScopeKind,ScopeRange)],Int)
input:
kind: For
sr: SR {branchStart = 2, branchEnd = 15}
node_coors: [
 Node_Coor {varDeclAt = 4, varFrame = SR {branchStart = 2, branchEnd = 15}},
 Node_Coor {varDeclAt = 9, varFrame = SR {branchStart = 7, branchEnd = 11}},
 Node_Coor {varDeclAt = 12, varFrame = SR {branchStart = 2, branchEnd = 15}}
]

output:
[
 ([For SR {branchStart = 2, branchEnd = 15}],4),
 ([For SR {branchStart = 2, branchEnd = 15}, If SR {branchStart = 7, branchEnd = 11}],9),
 ([For SR {branchStart = 2, branchEnd = 15}],12)
}
 -}
 -- sr: the range of the if branch, or for branch, in which this fun is being called
 -- cfg: the CFG of the current method
 -- the list: the coordinates in which the var is being assigned / reassigned
createSymReason :: (CFGT.Kind,CFGT.ScopeRange) -> CFGT.CFG -> [CFGT.Node_Coor] -> [SymReason]
createSymReason (kind,sr) cfg = map $ \node_coor ->
  let one
        | CFGT.varFrame node_coor == sr = [(kind,sr)]
        | otherwise = flip dropWhile (CFG.getPathToScope (CFGT.varFrame node_coor) cfg)
            $ \(_,scopeRange) -> CFGT.branchEnd scopeRange < CFGT.branchStart sr
  in (one,CFGT.varDeclAt node_coor)

------------------------------
------------------------------
------------------------------

-- pretty print the SymExpr, and ignore the SymType (like in `SymVar`, `SymArray`)
ppSymExpr_no_symType :: SymExpr -> String
ppSymExpr_no_symType = \case
  SymNum num -> show num
  SymInt num -> show num
  SymDouble num -> show num
  SymFloat  num -> show num
  SBool b -> show b
  SymString str -> str
  SBin e1 op e2 -> printf "(%s) %s (%s)"
      (ppSymExpr_no_symType e1) (show op) (ppSymExpr_no_symType e2)
  SNot e -> printf "!(%s)" (ppSymExpr_no_symType e)
  SymNull t -> case t of
    String -> "null"
    Int -> "0"
    Array _ -> "null"
    _ -> error $ "TODO1: ppSymExpr_no_symType ==> " ++ show t
  SymVar _ s _ -> s
  SymArray _ _ elems -> printf "[%s]" $ intercalate ", " (map ppSymExpr_no_symType elems)
  SArrayIndexAccess _ arrName (_,arrIndexExpr) ->
    printf "%s[%s]" arrName (ppSymExpr_no_symType arrIndexExpr)
  SymUnknown (_,symExpr) _ -> printf "(Last Known Value: %s)" (ppSymExpr_no_symType symExpr)
  SObjAcc li -> intercalate "." li
  SException Int exceptionType exceptionName -> printf "%s %s" exceptionType exceptionName
  SymFun ToString symExpr -> printf "toString(%s)" (ppSymExpr_no_symType symExpr)
  symExpr -> error $ "TODO2: ppSymExpr_no_symType ==> " ++ show symExpr

------------------------------
------------------------------
------------------------------

isUnknownType :: SymType -> Bool
isUnknownType = \case
  UnknownGlobalVarSymType -> True
  UnknownNumSymType -> True
  _ -> False

-- `learnsFrom` extracts informations about SymTypes of Vars in `new`
-- and inherits them to `orig`
learnsFrom :: SymStateEnv -> SymStateEnv -> SymStateEnv
learnsFrom orig new = let
  loc = "SymbolicExecution.Internal.Internal.learnsFrom"
  in Map.foldlWithKey' (\theEnv k vNew -> case k of
  VarName vn -> case Map.lookup k theEnv of
    Nothing -> theEnv
    Just vOrig -> let
      t1 = toSymType2 vNew
      t2 = toSymType2 vOrig
      in if
        | isUnknownType t1 && not (isUnknownType t2) -> error $ printf "%s -> won't happen" loc
        | t1 == t2 -> theEnv
        | t1 `isInstanceOf` t2 -> -- every occurrence of `vn` in `theEnv`
                                  -- should have the type t1
            flip Map.mapWithKey theEnv $ \kOrig2 vOrig2 -> case (kOrig2,vOrig2) of
              (VarName vn2,_)
                | vn2 == vn -> cast t1 vOrig2
                | otherwise -> vOrig2
              _ -> error $ printf "TODO: %s" loc
  _ -> theEnv
  ) orig new

getFunName :: SymStateEnv -> String
getFunName se = case Map.lookup MethodHandle se of
  Just (SMethodHandle _ funName) -> funName
  Nothing -> error "SymbolicExecution.Internal.Internal.getFunName.getFunName ==> won't happen"

getFactAbout :: [LoopExitFact] -> String -> Maybe LoopExitFact
getFactAbout loopExitFacts vn = flip find loopExitFacts $ \loopExitFact -> case loopExitFact of
  LoopExitFactRange vn2 _ _ -> vn == vn2
  LoopExitFactValue vn2 _   -> vn == vn2

-------------------
-------------------
-------------------

createStateChangingConditions :: SymExpr -> [StateChangingCondition]
createStateChangingConditions cond = let
  loc = "SymbolicExecution.Internal.Internal.createStateChangingConditions"
  logContents = [("cond",show cond)]
  in case cond of
       -----
       SBin expr1@(SArrayIndexAccess _ vn1 _)
            Eq
            expr2@(SArrayIndexAccess _ vn2 _) -> error
              $ constructErrorMsg loc "TODO1" $ logContents ++ [
                  ("expr1",show expr1),
                  ("expr2",show expr2)]
       -----
       SBin expr1 And expr2 -> error
         $ constructErrorMsg loc "TODO2" $ logContents ++ [
                  ("expr1",show expr1),
                  ("expr2",show expr2)]
       -----
       SBin expr1 Or expr2 -> error
         $ constructErrorMsg loc "TODO3" $ logContents ++ [
                  ("expr1",show expr1),
                  ("expr2",show expr2)]
       -----
       SBin expr1@(SArrayIndexAccess _ vn (_,indexSymExpr)) Eq expr2 -> (:[]) $
         ElemInArray vn indexSymExpr expr2
       -----
       SBin expr1 Eq expr2@(SArrayIndexAccess _ vn (_,indexSymExpr)) -> (:[]) $
         ElemInArray vn indexSymExpr expr1
       -----
       _ -> (:[]) $ Condition cond

stateChangingCondition_2_symExprs :: SymType -> StateChangingCondition -> SymExpr
stateChangingCondition_2_symExprs symType = \case
  ElemInArray arrayName counterSymExpr value_2_exclude ->
    SBin (SArrayIndexAccess symType arrayName ([],counterSymExpr)) Eq value_2_exclude
  Condition symExpr -> symExpr

--
isForAccumulatorSymExpr :: CFGT.ScopeRange -> SymExpr -> Bool
isForAccumulatorSymExpr branchRange symExpr = let
  loc = "SymbolicExecution.Internal.Internal.isForAccumulatorSymExpr"
  logContents = [
    ("branchRange",show branchRange),
    ("symExpr",show symExpr)] in case symExpr of
  SymVar _ _ li -> flip any li $ \case
    ForAccumulator br _ -> branchRange == br
  SymArray _ mSymExpr _ -> maybe False (isForAccumulatorSymExpr branchRange) mSymExpr
  SBin expr1 _ expr2 -> any (isForAccumulatorSymExpr branchRange) [expr1,expr2]
  SArrayIndexAccess _ _ _ -> False
  SymInt _ -> False
  SymNum _ -> False
  SymDouble _ -> False
  SymFloat _ -> False
  SBool _ -> False
  SymString _ -> False
  SObjAcc _ -> False
  SymNull _ -> False
  _ -> error $ constructErrorMsg loc "TODO" logContents

getArrayAccess :: SymStateEnv -> Maybe SymExpr
getArrayAccess env = let
  loc = "SymbolicExecution.Internal.Internal.getArrayAccess" in
  flip fmap (Map.lookup ArrayAccess env) $ \case
    a@(SymArrayAccess _) -> a
    a -> error $ constructErrorMsg loc "won't happen" [("a",show a)]

-- This function checks if an expression accesses an array,
-- and if so, then it's a right. If not, then Left
createArrayAccessionInfo_er :: ExecutionResult -> [String] -> Either SymExpr ArrayAccessionInfo
createArrayAccessionInfo_er er formalParms = let
  loc = "SymbolicExecution.Internal.Internal.createArrayAccessionInfo_er"
  logContents = [
    ("er",show er),
    ("formalParms",show formalParms)] in
  case er of
    ER_ArrayCallExpr callExpr _ -> createArrayAccessionInfo ([],callExpr) formalParms
    _ -> case getSymExpr er of
      Nothing -> error $ constructErrorMsg loc "TODO" logContents
      Just symExpr -> Left symExpr
    
createArrayAccessionInfo :: ([String],SymExpr) -> [String] -> Either SymExpr ArrayAccessionInfo
createArrayAccessionInfo (indexVars,symExpr) formalParms = let
  loc = "SymbolicExecution.Internal.Internal.createArrayAccessionInfo"
  logContents = [
    ("symExpr",show symExpr),
    ("indexVars",show indexVars),
    ("formalParms",show formalParms)] in
  case symExpr of
    SArrayIndexAccess arrType arrName (arrayIndexAccessVars,indexSymExpr) -> let
      indexVarNames = getVarNames3 indexSymExpr
      vars = nub $ arrayIndexAccessVars ++ indexVars in if
      | isConstant indexSymExpr ||
        all (`elem` formalParms) indexVarNames -> Right $ ViaConstantIndex
          $ (,,) arrType arrName (vars,indexSymExpr)
      | otherwise -> Right $ ViaNonConstantIndex
          $ (,,) arrType arrName (vars,indexSymExpr)
    SObjAcc _ -> error $ constructErrorMsg loc "TODO3" logContents
    _ -> Left symExpr

hasViaNonConstantIndex :: ArrayAccessionInfo -> Bool
hasViaNonConstantIndex = \case
  ViaNonConstantIndex _ -> True
  ReAssignment (either_info1,either_info2) -> any hasViaNonConstantIndex
    $ catMaybes
    $ map hush [either_info1,either_info2]
  _ -> False

hasViaConstantIndex :: ArrayAccessionInfo -> Bool
hasViaConstantIndex = \case
  ViaConstantIndex _ -> True
  ReAssignment (either_info1,either_info2) -> any hasViaConstantIndex
    $ catMaybes
    $ map hush [either_info1,either_info2]
  _ -> False

-- extract specific informations from the Map.
-- so far, these informations are: ArrayAccess.
-- in case more informations need to be extracted, then this can and must be extended
getEssentials :: [SymStateEnv] -> [(SymStateKey,SymExpr)]
getEssentials envs = sort
  $ map (\li@((k,v):rest) -> (,) k $ combine_clean (v : map snd rest))
  $ groupBy (\(fst1,_) (fst2,_) -> fst1 == fst2)
  $ sort
  $ foldl' (\acc theEnv -> acc ++ Map.foldMapWithKey getting theEnv) [] envs
  where
  -- flatten SymExprs which share the same nature
  -- and delete duplicates
  combine_clean :: [SymExpr] -> SymExpr
  combine_clean symExprs = let
    loc = "SymbolicExecution.Internal.getEssentials.combine_clean" in case symExprs of
    (SymArrayAccess li1 : rest) -> SymArrayAccess $ nub
      $ li1 ++ concat [li2 | SymArrayAccess li2 <- rest]
    _ -> error $ constructErrorMsg loc "TODO"
      [("symExprs",show symExprs)]
  -- put similar keys next to each other
  sort :: [(SymStateKey,SymExpr)] -> [(SymStateKey,SymExpr)]
  sort everyThing = let
    loc = "SymbolicExecution.Internal.getEssentials.sort"
    logContents = [("everyThing",show everyThing)]
    in case everyThing of
         [] -> []
         (a@(ArrayAccess,_) : rest) -> let
           symArrayAccesses = [a | a@(ArrayAccess,_) <- rest]
           newRest = rest \\ symArrayAccesses
           in (a : symArrayAccesses) ++ sort newRest
         _ -> error $ constructErrorMsg loc "TODO" logContents
  getting :: SymStateKey -> SymExpr -> [(SymStateKey,SymExpr)]
  getting k v = case (k,v) of
    (ArrayAccess,SymArrayAccess _) -> [(k,v)]
    (ScopeRange _,SIte _ ifEnv maybeElseEnv) -> 
      getEssentials [ifEnv,maybe Map.empty id maybeElseEnv]
    --(ScopeRange _,SLoop) ->
    _ -> []

combine_clean_sort_symArrayAccesses :: [SymExpr] -> SymExpr
combine_clean_sort_symArrayAccesses symExprs = let
  loc = "SymbolicExecution.Internal.getEssentials\
        \.combine_clean_symArrayAccesses" in case symExprs of
  (SymArrayAccess li1 : rest) -> SymArrayAccess $ nub
      $ sortOn (\(coor,_) -> CFGT.varDeclAt coor)
      $ li1 ++ concat [li2 | SymArrayAccess li2 <- rest]
  _ -> error $ constructErrorMsg loc "TODO"
    [("symExprs",show symExprs)]

hush :: Either a b -> Maybe b
hush = \case
  Left _ -> Nothing
  Right x -> Just x

getFalsifiedConditionalBranches :: [ExecutionResult] -> [ExecutionResult]
getFalsifiedConditionalBranches = concatMap $ \er -> case er of
  ER_FalsifiedConditionalBranch _ _ -> [er]
  ER_Summary _ er -> getFalsifiedConditionalBranches [er]
  ER_IfExpr _ _ (_,if_ers) (_,else_ers) -> getFalsifiedConditionalBranches $ if_ers ++ else_ers
  _ -> []

getLoopSummaries :: SymStateEnv -> [LoopSummary]
getLoopSummaries env = let
  loc = "SymbolicExecution.Internal.Internal.getLoopSummaries" in
  flip Map.foldMapWithKey env $ \case
    ScopeRange _ -> \case
      SLoop _ _ _ mLoopSummary _ -> maybe [] (:[]) mLoopSummary
      _ -> []
    _ -> const []

get_ER_ForAccumulatorDetected :: [ExecutionResult] -> [ExecutionResult]
get_ER_ForAccumulatorDetected = concatMap $ \er -> case er of
  ER_ForAccumulatorDetected _ _ -> [er]
  ER_Summary _ er -> get_ER_ForAccumulatorDetected [er]
  ER_IfExpr _ _ (_,if_ers) (_,else_ers) -> get_ER_ForAccumulatorDetected $ if_ers ++ else_ers
  _ -> []

-------------------
-------------------
-------------------

isLoopCounter :: String -> LoopSummary -> Bool
isLoopCounter counterName loopSummary = let
  loc = "SymbolicExecution.Internal.isLoopCounter"
  in counterName `elem` loopCounters loopSummary

isLoopCounterIncreasing :: String -> LoopSummary -> Bool
isLoopCounterIncreasing counterName loopSummary = let
  loc = "SymbolicExecution.Internal.isLoopCounterIncreasing" in
  case lookup counterName (loopFrameTargetsDevelopmentTrajectory loopSummary) of
    Just (Increasing _) -> True
    _ -> False

isLoopCounterDecreasing :: String -> LoopSummary -> Bool
isLoopCounterDecreasing counterName loopSummary = let
  loc = "SymbolicExecution.Internal.isLoopCounterDecreasing" in
  case lookup counterName (loopFrameTargetsDevelopmentTrajectory loopSummary) of
    Just (Decreasing _) -> True
    _ -> False

isReadOnlyBoundViaStabilityFacts :: SymExpr -> LoopSummary -> Bool
isReadOnlyBoundViaStabilityFacts bound summary =
  any (\tu -> p1 tu)
      (loopBoundStabilityFacts summary) where
  p1 (expr,trajectory) = expr == bound && trajectory == ReadOnly

isReadOnlyBoundViaReadOnlyVars :: SymExpr -> LoopSummary -> Bool
isReadOnlyBoundViaReadOnlyVars bound summary =
  getVarName bound `elem` loopReadOnlyVars summary

initFactsHasCounter :: String -> LoopSummary -> Bool
initFactsHasCounter counterName summary =
  any (\(name, _) -> name == counterName)
      (loopInitFacts summary)

loopGuardHasCounter :: String -> LoopSummary -> Bool
loopGuardHasCounter counterName summary = case loopGuard summary of
  Nothing -> False
  Just g -> counterName `existsIn` g

loopCounterBoundsHasCounter :: String -> LoopSummary -> Bool
loopCounterBoundsHasCounter counterName summary =
  any (\(_,(_,name),_) -> name == counterName)
      (loopCountersBounds summary)

loopDecreasesCandidatesHasCounter :: String -> LoopSummary -> Bool
loopDecreasesCandidatesHasCounter counterName summary =
  any (counterName `existsIn`) (loopDecreasesCandidate summary)

isOne :: SymExpr -> Bool
isOne symExpr = let
  loc = "SymbolicExecution.Internal.isOne" in
  case symExpr of
    SymInt 1 -> True
    SymInt _ -> False
    _ -> error $ constructErrorMsg loc "TODO" [("symExpr",show symExpr)]

isLoopCountersTag :: LoopSummaryTag -> Bool
isLoopCountersTag = \case
  LoopCounters -> True
  _ -> False

isLoopFrameTargetsDevelopmentTrajectoryTag :: LoopSummaryTag -> Bool
isLoopFrameTargetsDevelopmentTrajectoryTag = \case
  LoopFrameTargetsDevelopmentTrajectory -> True
  _ -> False

isLoopCountersBoundsTag :: LoopSummaryTag -> Bool
isLoopCountersBoundsTag = \case
  LoopCountersBounds -> True
  _ -> False

isLoopGuardTag :: LoopSummaryTag -> Bool
isLoopGuardTag = \case
  LoopGuard -> True
  _ -> False

isLoopBoundStabilityFactsTag :: LoopSummaryTag -> Bool
isLoopBoundStabilityFactsTag = \case
  LoopBoundStabilityFacts -> True
  _ -> False

isLoopReadOnlyVarsTag :: LoopSummaryTag -> Bool
isLoopReadOnlyVarsTag = \case
  LoopReadOnlyVars -> True
  _ -> False

isLoopFrameTargetsTag :: LoopSummaryTag -> Bool
isLoopFrameTargetsTag = \case
  LoopFrameTargets -> True
  _ -> False

isLoopDecreasesCandidateTag :: LoopSummaryTag -> Bool
isLoopDecreasesCandidateTag = \case
  LoopDecreasesCandidate -> True
  _ -> False

isLoopInitFactsTag :: LoopSummaryTag -> Bool
isLoopInitFactsTag = \case
  LoopInitFacts -> True
  _ -> False

isCounterPattern :: LoopPattern -> Bool
isCounterPattern = \case
  CounterPattern _ -> True
  _ -> False

isBoundPattern :: LoopPattern -> Bool
isBoundPattern = \case
  BoundPattern _ -> True
  _ -> False

filterLoopPatterns ::
  (LoopPattern -> Bool) -> (LoopSummaryTag -> Bool) ->
  [(LoopPattern,[LoopSummaryTag])] -> [(LoopPattern,[LoopSummaryTag])]
filterLoopPatterns loopPatternPredicate templateTagPredicate loopPatternsInfos = [(loopPattern,relevantTags)
      | (loopPattern,tags) <- loopPatternsInfos
      , loopPatternPredicate loopPattern
      , let relevantTags = filter templateTagPredicate tags
      ]

-- looks at all loop patterns,
-- and keeps only the EarlyReturn and LinearSearch which address same conditions
-- then returns only their conditions.
--
-- This function was primarily implemented to be used in JML.Internal.LoopInvariants.inferSearchExclusionTemplates
--   in order to 1) decide if a SearchExclusionTemplate is in effect,
--               2) and to get the informations needed to build the invariant.
getSimilar_linearSearch_earlyReturn ::
  [(LoopPattern,[LoopSummaryTag])] -> [(StateChangingConditions,(CFGT.Node_Coor,Maybe SymExpr))]
getSimilar_linearSearch_earlyReturn loopPatternsInfos = case loopPatternsInfos of
  [] -> []
  ((SearchPattern (LinearSearch tuple),_) : rest) -> case lookup (ControlFlowPattern $ EarlyReturn tuple) loopPatternsInfos of
    Just _ -> let
      newRest = [a
        | a@(loopPattern,_) <- rest
        , case loopPattern of
            ControlFlowPattern (EarlyReturn tu) -> tu /= tuple
            _ -> True
        ]
      in tuple : getSimilar_linearSearch_earlyReturn newRest
  ((ControlFlowPattern (EarlyReturn tuple),_) : rest) -> case lookup (SearchPattern $ LinearSearch tuple) loopPatternsInfos of
    Just _ -> let
      newRest = [a
        | a@(loopPattern,_) <- rest
        , case loopPattern of
            SearchPattern (LinearSearch tu) -> tu /= tuple
            _ -> True
        ]
      in tuple : getSimilar_linearSearch_earlyReturn newRest
  (_ : rest) -> getSimilar_linearSearch_earlyReturn rest

