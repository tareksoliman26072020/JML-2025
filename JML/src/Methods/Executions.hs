{-# Language LambdaCase #-}
module Methods.Executions where

import Text.ParserCombinators.Parsec (parse)
import Data.Either (fromRight)
import Methods.JavaMethod (javaMethodInputs)
import Parser.ParseStmt (parseExtDecl)

import qualified CFG.Types as CFGT (CFG)
import qualified SymbolicExecution.Types as SYT (SymbolicExecution, SymbolicExecutionValue, SymExpr(..), SymbolicExecutionKey, SymStateKey(..), ExecutionResult)
import qualified JML.Types as JMLT
import qualified Data.Map as Map

import SymbolicExecution.Method (runCFG)
import JML.Method (runSE)
import JML.Internal.Internal (cfg_se_2_map, se_2_map)

import CFG.CFG (exec)

getCFGs :: [(String,Int,CFGT.CFG)]
getCFGs = flip map javaMethodInputs $ \(funName,groupNumber,source) ->
  (funName, groupNumber, exec $ fromRight undefined $ parse parseExtDecl "" source)

thrd :: (a,b,c) -> c
thrd (_,_,elm) = elm

cfgs :: [CFGT.CFG]
cfgs = map thrd getCFGs

getSymbolicExecutions :: [(String,Int,SYT.SymbolicExecution)]
getSymbolicExecutions = flip map getCFGs $ \(methodName,groupNumber,cfg) -> let
    (_,_,_,symbolicExecution) = runCFG cfgs cfg Nothing Nothing
    in (methodName,groupNumber,symbolicExecution)

get_CFGs_SymbolicExecutions :: [(CFGT.CFG,SYT.SymbolicExecution,[SYT.ExecutionResult])]
get_CFGs_SymbolicExecutions = flip map getCFGs $ \(methodName,groupNumber,cfg) -> let
    (_,_,ers,symbolicExecution) = runCFG cfgs cfg Nothing Nothing
    in (cfg,symbolicExecution,ers)

getSLoops :: [(String,Int,[SYT.SymbolicExecutionValue])]
getSLoops = do
  (funName,groupNumber,sy) <- getSymbolicExecutions
  return
    $ (,,) funName groupNumber
    $ Map.elems
    $ flip Map.filterWithKey sy
    $ \case SYT.ScopeRange _ -> \case
              SYT.SLoop _ _ _ _ _ -> True
              _ -> False
            _ -> const False

symbolicExecutions :: Map.Map String SYT.SymbolicExecution
symbolicExecutions = se_2_map $ map thrd getSymbolicExecutions

cfgs_ses :: Map.Map String (CFGT.CFG,SYT.SymbolicExecution,[SYT.ExecutionResult])
cfgs_ses = cfg_se_2_map get_CFGs_SymbolicExecutions
