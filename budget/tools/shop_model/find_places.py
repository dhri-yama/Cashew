"""Lists the parts of the Overture Maps places data that cover India."""
import pyarrow.fs as fs, pyarrow.parquet as pq
from concurrent.futures import ThreadPoolExecutor
import json
s=fs.S3FileSystem(anonymous=True,region='us-west-2')
base='overturemaps-us-west-2/release/2026-12-16.0/theme=places/type=place/'
fl=[f.path for f in s.get_file_info(fs.FileSelector(base))]
print(len(fl))
def m(p):
    f=pq.ParquetFile(s.open_input_file(p)); md=f.metadata
    names=[md.row_group(0).column(i).path_in_schema for i in range(md.num_columns)]
    ix={k:names.index('bbox.'+k) for k in('xmin','xmax','ymin','ymax')}
    out=[]
    for r in range(md.num_row_groups):
        g=md.row_group(r); st={k:g.column(i).statistics for k,i in ix.items()}
        if st['xmin'].min<97.5 and st['xmax'].max>68 and st['ymin'].min<35.5 and st['ymax'].max>6.5: out.append((p,r,g.num_rows,st['xmin'].min,st['xmax'].max,st['ymin'].min,st['ymax'].max))
    return out,str(f.schema_arrow) 
with ThreadPoolExecutor(16) as ex: res=list(ex.map(m,fl))
rg=[x for r in res for x in r[0]]
print(len(rg),sum(x[2] for x in rg)); json.dump(rg,open('rg.json','w'))
