"""Downloads the names and types of Indian places to in.parquet."""
import pyarrow.fs as fs, pyarrow.parquet as pq, pyarrow as pa, pyarrow.compute as pc, json, time
from concurrent.futures import ThreadPoolExecutor
s=fs.S3FileSystem(anonymous=True,region='us-west-2'); rg=json.load(open('rg.json')); t=time.time()
def g(x):
    if time.time()-t>420: return None
    for _ in range(3):
        try:
            T=pq.ParquetFile(s.open_input_file(x[0])).read_row_group(x[1],columns=[c for c in ['names.primary','addresses.list.element.country','confidence','categories.primary','taxonomy.primary','basic_category']])
            break
        except Exception as e: err=e
    else: print(err); return None
    c=[ (a[0]['country'] if a else None) for a in T['addresses'].to_pylist()]
    m=pa.array([v=='IN' for v in c]); T=T.filter(m)
    d={'name':pc.struct_field(T['names'],'primary'),'conf':T['confidence']}
    if 'categories' in T.column_names: d['cat']=pc.struct_field(T['categories'],'primary')
    if 'taxonomy' in T.column_names: d['tax']=pc.struct_field(T['taxonomy'],'primary')
    if 'basic_category' in T.column_names: d['basic']=T['basic_category']
    return pa.table(d)
with ThreadPoolExecutor(12) as ex: r=[x for x in ex.map(g,rg) if x is not None]
T=pa.concat_tables(r); pq.write_table(T,'in.parquet'); print(len(r),T.num_rows,T.schema,time.time()-t)
