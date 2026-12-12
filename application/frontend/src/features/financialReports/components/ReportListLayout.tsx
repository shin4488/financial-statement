import React from 'react';
import {
  Link as RouterLink,
  useNavigate,
  useSearchParams,
} from 'react-router-dom';
import { useDispatch, useSelector } from 'react-redux';
import {
  AppBar,
  Autocomplete,
  Box,
  Checkbox,
  Chip,
  FormControl,
  FormControlLabel,
  Grid,
  IconButton,
  InputAdornment,
  InputLabel,
  Link,
  List,
  ListItem,
  ListItemText,
  MenuItem,
  Select,
  SelectChangeEvent,
  TextField,
  Toolbar,
  Tooltip,
} from '@mui/material';
import { visuallyHidden } from '@mui/utils';
import InfoIcon from '@mui/icons-material/Info';
import SearchIcon from '@mui/icons-material/Search';
import { AppDispatch, RootState } from '@/store/store';
import { changeAutoPlayStatus } from '@/store/slices/autoPlayStatusSlice';
import { writeLocalStorage } from '@/utils/localStorage';
import {
  autoPlayStatusLocalStorageKey,
  CashFlowTypeValue,
  cashFlowTypes,
} from '@/constants/values';
import { SiteFooter } from '@/features/siteLayout/SiteFooter';
import { trackEvent } from '@/plugins/firebase/analytics';
import { searchAnalytics } from '../analytics';
import { siteRoutes } from '@/features/siteLayout/siteRoutes';
import {
  normalizeStockCode,
  parseCashFlowType,
  parseStockCodes,
} from '@/features/financialReports/searchCriteria';

// 一覧ページのシェル（AppBar・フッター）。検索条件はURLクエリを正とするためReduxには置かず、
// 自動切替だけはautoPlayStatusSliceを共有する
// （AppCarouselがそこを参照しており、二重管理を避けるため）
export function ReportListLayout({ children }: { children: React.ReactNode }) {
  const navigate = useNavigate();
  const [searchParams] = useSearchParams();
  const dispatch = useDispatch<AppDispatch>();
  const isAutoPlay = useSelector(
    (state: RootState) => state.autoPlayStatus.isAutoPlay,
  );

  // 表示（チップ・セレクト）も送信側と同じパースを通す: 表示と検索結果を食い違わせない
  const stockCodes = parseStockCodes(searchParams);
  const cashFlowType = parseCashFlowType(searchParams);

  const applyQuery = (codes: string[], cfType: CashFlowTypeValue) => {
    const next = new URLSearchParams();
    if (codes.length > 0) {
      next.set('stock-codes', codes.join(','));
    }
    if (cfType !== 'none') {
      next.set('cash-flow-type', cfType);
    }
    const query = next.toString();
    if (query !== searchParams.toString()) {
      trackEvent('search_submit', searchAnalytics(next));
    }
    navigate(query ? `/?${query}` : '/');
  };

  // その場で分かる最小限のヒントだけを出し、詳しい読み方は静的ページ（/guide）に誘導する
  // （説明を二重に持たない。ツールチップはタッチでも15秒開いたままなのでリンクを押せる）
  const infoTooltip = (
    <Tooltip
      // ボタンの名前は「カードの見方」のままにし、ツールチップの中身は開いている間の説明として伝える
      describeChild
      placement="bottom-start"
      enterTouchDelay={0}
      leaveTouchDelay={15000}
      title={
        <List dense disablePadding>
          <ListItem disablePadding dense>
            <ListItemText primary="カードはBS → PL → CF → フリーCF → ROE・ROAの順に切り替わります（BS・PLは構成比%、CF・フリーCFは百万円）。" />
          </ListItem>
          <ListItem disablePadding dense>
            <ListItemText
              primary={
                <>
                  グラフの見方・対応している会計基準は
                  <Link
                    component={RouterLink}
                    to={siteRoutes.guide}
                    color="inherit"
                    underline="always"
                  >
                    「財務三表の読み方」
                  </Link>
                  をご覧ください
                </>
              }
            />
          </ListItem>
        </List>
      }
    >
      <IconButton size="small" aria-label="カードの見方">
        <InfoIcon fontSize="small" />
      </IconButton>
    </Tooltip>
  );

  return (
    <>
      <AppBar position="sticky" color="default">
        <Toolbar sx={{ ml: -4 }} variant="dense">
          <Box sx={{ flexGrow: 1 }}>
            <Grid container>
              <Grid size={{ xs: 3, sm: 2 }}>
                <FormControl>
                  <FormControlLabel
                    control={
                      <Checkbox
                        checked={isAutoPlay}
                        onChange={(event) => {
                          trackEvent('analysis_interaction', {
                            interaction_type: event.target.checked
                              ? 'autoplay_on'
                              : 'autoplay_off',
                          });
                          dispatch(changeAutoPlayStatus(event.target.checked));
                          writeLocalStorage(
                            autoPlayStatusLocalStorageKey,
                            String(event.target.checked),
                          );
                        }}
                      />
                    }
                    label="自動切替"
                    labelPlacement="start"
                  />
                </FormControl>
              </Grid>

              <Grid size={{ xs: 5, sm: 2 }}>
                <InputLabel id="cash-flow-type-label">
                  キャッシュフロー
                </InputLabel>
                <Select
                  // labelIdで結び付けると、ラベルを押したときに選択欄へフォーカスを移す処理が加わるため、名前だけを結び付ける。
                  // 選択欄の名前は、ラベルと選んでいる値になる
                  SelectDisplayProps={{
                    id: 'cash-flow-type-select',
                    'aria-labelledby':
                      'cash-flow-type-label cash-flow-type-select',
                  }}
                  MenuProps={{
                    slotProps: {
                      list: { 'aria-labelledby': 'cash-flow-type-label' },
                    },
                  }}
                  variant="standard"
                  value={cashFlowType}
                  onChange={(event: SelectChangeEvent<CashFlowTypeValue>) => {
                    applyQuery(
                      stockCodes,
                      event.target.value as CashFlowTypeValue,
                    );
                  }}
                >
                  {cashFlowTypes.map((item) => (
                    <MenuItem key={item.value} value={item.value}>
                      {item.raises_or_falls.map((arrow: string, index) => (
                        <Box
                          component="span"
                          key={index}
                          sx={{
                            color:
                              arrow === '↓' ? 'negative.main' : 'positive.main',
                          }}
                        >
                          {arrow}
                        </Box>
                      ))}
                      {item.text}
                    </MenuItem>
                  ))}
                </Select>
              </Grid>

              <Grid size={{ xs: 4, sm: 8 }}>
                <Autocomplete
                  options={[]}
                  freeSolo
                  multiple
                  // 検索と同じ正規化で比べ、大文字・小文字や前後の空白だけ違うコードは入力済みとして追加しない
                  isOptionEqualToValue={(option, value) =>
                    normalizeStockCode(option) === normalizeStockCode(value)
                  }
                  onChange={(event, codes) => {
                    applyQuery(codes as string[], cashFlowType);
                  }}
                  renderValue={(values: string[], getItemProps) =>
                    values.map((value, index) => {
                      return (
                        <Chip
                          label={value}
                          {...getItemProps({ index })}
                          key={index}
                        />
                      );
                    })
                  }
                  value={stockCodes}
                  renderInput={(params) => (
                    <TextField
                      {...params}
                      variant="standard"
                      label="証券コードで検索（複数可）"
                      slotProps={{
                        ...params.slotProps,
                        input: {
                          ...params.slotProps.input,
                          startAdornment: (
                            <>
                              <InputAdornment position="start">
                                <SearchIcon />
                              </InputAdornment>
                              {params.slotProps.input.startAdornment}
                            </>
                          ),
                        },
                      }}
                    />
                  )}
                />
              </Grid>
            </Grid>
          </Box>

          <Box sx={{ display: 'flex' }}>{infoTooltip}</Box>
        </Toolbar>
      </AppBar>

      <Box component="main">
        {/* 一覧ページは見出しを表示しないため、スクリーンリーダーで見出しから移動できるよう、見えない h1 を置く */}
        <Box component="h1" sx={visuallyHidden}>
          財務諸表の一覧
        </Box>
        {children}
      </Box>

      <SiteFooter />
    </>
  );
}
